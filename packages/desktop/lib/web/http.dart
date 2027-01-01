// dart:io's HttpClient in a browser, under HttpOverrides: the app's requests
// go as they do installed. Which way out each takes is decided by its
// address, before it's sent, never by trying:
//
// - Hosts known to allow any origin to read them ([_open]: Listenjar's API,
//   Apple's podcast directory and its artwork, YouTube's thumbnails): the
//   browser's own fetch. It keeps its own User-Agent; nothing there minds.
// - Everyone else (podcast hosts, whose feeds and artwork mostly allow no
//   origin; a YouTube playlist's own cover, [_shut]; and YouTube, which ties
//   a stream's address to the address that asked for it): the backend's
//   tunnel (apps/backend's tunnel.ts), with
//   libcurl.js speaking TLS and HTTP in the page, so the server carries bytes
//   it can't read and the app's headers go out untouched. libcurl.js is
//   loaded with the first such request.
//
// What plays is neither: the browser's player fetches a podcast's file by
// itself (sound_web.dart).
//
// Only what the app uses of HttpClient is here; the rest throws
// NoSuchMethodError.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../config.dart';
import '../human_check.dart';
import 'tunnel.dart';

final class BrowserHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client();
}

final class _Client implements HttpClient {
  Duration _idleTimeout = const Duration(seconds: 15);
  @override
  Duration get idleTimeout => _idleTimeout;

  /// The browser keeps its own connections. The app cuts this short when
  /// those there are may be dead (net.dart's closeIdle), as the tunnel's may.
  @override
  set idleTimeout(Duration timeout) {
    if (timeout < _idleTimeout) unawaited(doubtTunnel());
    _idleTimeout = timeout;
  }
  @override
  Duration? connectionTimeout;
  @override
  int? maxConnectionsPerHost;
  @override
  bool autoUncompress = true;
  @override
  String? userAgent;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async => _Request(method.toUpperCase(), url);
  @override
  Future<HttpClientRequest> getUrl(Uri url) => openUrl('GET', url);
  @override
  Future<HttpClientRequest> postUrl(Uri url) => openUrl('POST', url);
  @override
  Future<HttpClientRequest> putUrl(Uri url) => openUrl('PUT', url);
  @override
  Future<HttpClientRequest> deleteUrl(Uri url) => openUrl('DELETE', url);
  @override
  Future<HttpClientRequest> headUrl(Uri url) => openUrl('HEAD', url);
  @override
  Future<HttpClientRequest> patchUrl(Uri url) => openUrl('PATCH', url);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Request implements HttpClientRequest {
  _Request(this.method, this.uri);

  @override
  final String method;
  @override
  final Uri uri;
  @override
  final HttpHeaders headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  int contentLength = -1;
  @override
  bool persistentConnection = true;
  @override
  bool bufferOutput = true;
  @override
  Encoding encoding = utf8;

  final _body = BytesBuilder(copy: false);
  final _abort = web.AbortController();
  final _done = Completer<HttpClientResponse>();
  Object? _aborted;
  _Response? _answered;
  bool _sent = false;

  @override
  Future<HttpClientResponse> get done => _done.future;

  @override
  void add(List<int> data) => _body.add(data);
  @override
  void write(Object? object) => _body.add(encoding.encode('$object'));
  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach(_body.add);
  @override
  Future<void> flush() async {}

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    _aborted = exception ?? const HttpException('Request has been aborted');
    _abort.abort();
    _answered?.drop();
    if (!_done.isCompleted) {
      _done.future.ignore();
      _done.completeError(_aborted!, stackTrace);
    }
  }

  @override
  Future<HttpClientResponse> close() {
    if (_sent) return _done.future;
    _sent = true;
    unawaited(_send());
    return _done.future;
  }

  Future<void> _send() async {
    if (_aborted != null) return;
    try {
      // "Only if it changed" doesn't go through the tunnel as asked: libcurl.js
      // never answers a request the server answers 304 (it gives the answer a
      // body, which a browser's Response refuses for that status, and the
      // fetch never settles), nor a HEAD the server gives a length (it waits
      // for that many bytes: curl's error 18 when the server ends the
      // stream, and no answer at all on a connection it keeps). So the tunnel asks
      // for the whole thing, and when its head names what the app already
      // has, says 304 itself and lets go of the body, which libcurl.js hands
      // over only as it's read.
      final ifNoneMatch = headers.value(HttpHeaders.ifNoneMatchHeader);
      final ifModifiedSince = headers.value(HttpHeaders.ifModifiedSinceHeader);
      final conditional = method == 'GET' && !_direct(uri) && (ifNoneMatch != null || ifModifiedSince != null);
      final sending = web.Headers();
      headers.forEach((name, values) {
        if (conditional && const {HttpHeaders.ifNoneMatchHeader, HttpHeaders.ifModifiedSinceHeader}.contains(name)) return;
        for (final value in values) {
          sending.append(name, value);
        }
      });
      final body = _body.takeBytes();
      final init = web.RequestInit(
        method: method,
        headers: sending,
        body: body.isEmpty && const {'GET', 'HEAD'}.contains(method) ? null : body.toJS,
        signal: _abort.signal,
        // The browser's fetch hides a redirect it doesn't follow, where it
        // leads included; the tunnel's hands it over as it came.
        redirect: followRedirects || _direct(uri) ? 'follow' : 'manual',
        // The app signs in with a header, never the browser's cookies.
        credentials: 'omit',
        // Nor does anyone hear which page asked: YouTube's picture hosts refuse
        // a request that names another site.
        referrerPolicy: 'no-referrer',
      );
      var response = await (_direct(uri) ? _fetch(uri, init) : tunnelled(uri.host, (await tunnel()).fetch('$uri'.toJS, init).toDart));
      final unchanged = conditional &&
        response.status == HttpStatus.ok &&
        (ifNoneMatch != null
          ? response.headers.get(HttpHeaders.etagHeader) == ifNoneMatch
          : response.headers.get(HttpHeaders.lastModifiedHeader) == ifModifiedSince);
      if (unchanged) {
        _Response(uri, response, _abort).drop();
        response = web.Response(null, web.ResponseInit(status: HttpStatus.notModified, headers: response.headers));
      }
      final answered = _answered = _Response(uri, response, _abort);
      // Aborted while the answer was on its way: nobody will read it.
      if (_done.isCompleted) return answered.drop();
      _done.complete(answered);
    } catch (e, stack) {
      if (_done.isCompleted) return;
      if (e is HumanCheckFailed) return _done.completeError(_aborted ?? e, stack);
      final detail = describe(e);
      if (!_direct(uri)) tunnelFailed(detail);
      // fetch says no more than "failed": no network, a refused connection
      // and a server that doesn't allow this origin all look alike.
      _done.completeError(_aborted ?? SocketException('The browser couldn’t reach ${uri.host} ($detail)'), stack);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What the browser answers [uri], asked once more after a GET whose
/// connection failed: one connection carries all of a host's requests at once
/// (HTTP/2), so when it drops (a slow, flaky way to YouTube's pictures) they
/// all fail together, and the browser tries none of them again.
Future<web.Response> _fetch(Uri uri, web.RequestInit init) async {
  try {
    return await web.window.fetch('$uri'.toJS, init).toDart;
  } catch (_) {
    if (init.method != 'GET' || init.signal!.aborted) rethrow;
  }
  await Future<void>.delayed(const Duration(milliseconds: 500));
  return web.window.fetch('$uri'.toJS, init).toDart;
}

/// Hosts that answer any origin (`Access-Control-Allow-Origin: *`, checked
/// 2026-12-02): Apple's podcast directory and the artwork it names, and the
/// thumbnails and channel pictures YouTube names. Not YouTube's pages, API or
/// media, and not Apple's newer chart (rss.marketingtools.apple.com).
final _open = RegExp(r'^itunes\.apple\.com$|(^|\.)(mzstatic\.com|ytimg\.com|ggpht\.com|googleusercontent\.com)$');

/// What YouTube's picture host answers no origin (checked 2026-12-11): a
/// playlist's own cover (`i.ytimg.com/pl_c/…`), the art of most playlists and
/// YouTube podcasts, and a thumbnail as WebP (`/vi_webp/`). A browser draws
/// neither, so they come through the tunnel.
final _shut = RegExp(r'^/(pl_c|vi_webp)/');

/// Whether the browser may ask [url] itself: Listenjar's API, the page's own
/// origin, or a host that lets anyone read it.
bool _direct(Uri url) {
  final api = currentConfig().api;
  return (url.host == api.host && url.port == api.port) ||
    url.origin == Uri.base.origin ||
    (_open.hasMatch(url.host) && !(url.host.endsWith('ytimg.com') && _shut.hasMatch(url.path)));
}

final class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this._asked, this._response, this._abort) {
    _response.headers.forEach(((JSString value, JSString name, JSAny? _) {
      headers.add(name.toDart, value.toDart);
    }).toJS);
  }

  final Uri _asked;
  final web.Response _response;
  final web.AbortController _abort;
  web.ReadableStreamDefaultReader? _reader;
  bool _dropped = false;

  /// Lets go of the body: a transfer nobody reads would hold its connection
  /// for good, and the tunnel has only so many to a host.
  void drop() {
    if (_dropped) return;
    _dropped = true;
    _abort.abort();
    final reader = _reader;
    if (reader != null) {
      reader.cancel().toDart.ignore();
    } else if (_response.body case final body? when !body.locked) {
      body.cancel().toDart.ignore();
    }
  }

  @override
  final HttpHeaders headers = _Headers();

  @override
  int get statusCode => _response.status;
  @override
  String get reasonPhrase => _response.statusText;
  @override
  int get contentLength => headers.contentLength;
  @override
  // As dart:io has it: a redirect the client was told not to follow, which
  // the tunnel hands over with where it leads. (The browser's own fetch never
  // shows one: it follows them all.)
  bool get isRedirect =>
    const {301, 302, 303, 307, 308}.contains(_response.status) && headers.value(HttpHeaders.locationHeader) != null;
  @override
  bool get persistentConnection => true;
  @override
  HttpClientResponseCompressionState get compressionState => HttpClientResponseCompressionState.notCompressed;

  /// A browser never says which address it reached.
  @override
  HttpConnectionInfo? get connectionInfo => null;

  /// The browser followed them and says only where it ended up.
  @override
  List<RedirectInfo> get redirects => switch (Uri.tryParse(_response.url)) {
    final at? when _response.redirected && at != _asked => [_Redirect(at)],
    _ => const [],
  };

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final body = _response.body;
    if (body == null) return const Stream<List<int>>.empty().listen(onData, onDone: onDone);
    if (_dropped) return const Stream<List<int>>.empty().listen(onData, onDone: onDone);
    final reader = _reader = body.getReader() as web.ReadableStreamDefaultReader;
    var cancelled = false;
    Completer<void>? resumed;
    void go() {
      final waiting = resumed;
      resumed = null;
      waiting?.complete();
    }

    late final StreamController<List<int>> chunks;
    Future<void> pump() async {
      try {
        while (!cancelled) {
          // Read no faster than it's taken: a download waits for the disk.
          if (chunks.isPaused) {
            await (resumed = Completer()).future;
            continue;
          }
          final next = reader.read().toDart;
          final read = await (_direct(_asked) ? next : tunnelled(_asked.host, next));
          if (read.done) break;
          if (read.value case final JSUint8Array chunk?) chunks.add(chunk.toDart);
        }
      } catch (e, stack) {
        if (!cancelled) {
          if (!_direct(_asked)) tunnelFailed(describe(e));
          chunks.addError(HttpException('The connection to ${_asked.host} broke ($e)', uri: _asked), stack);
        }
      }
      if (!cancelled) await chunks.close();
    }

    chunks = StreamController<List<int>>(
      onListen: () => unawaited(pump()),
      onResume: go,
      onCancel: () {
        cancelled = true;
        go();
        drop();
      },
    );
    return chunks.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Redirect implements RedirectInfo {
  const _Redirect(this.location);
  @override
  final Uri location;
  @override
  int get statusCode => HttpStatus.found;
  @override
  String get method => 'GET';
}

final class _Headers implements HttpHeaders {
  final _values = <String, List<String>>{};

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];
  @override
  String? value(String name) => switch (this[name]) {
    null => null,
    [final one] => one,
    _ => throw HttpException('More than one value for header $name'),
  };

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) =>
    _values.putIfAbsent(name.toLowerCase(), () => []).add('$value');
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) => _values[name.toLowerCase()] = ['$value'];
  @override
  void removeAll(String name) => _values.remove(name.toLowerCase());
  @override
  void forEach(void Function(String name, List<String> values) action) => _values.forEach(action);

  @override
  int get contentLength => int.tryParse(value(HttpHeaders.contentLengthHeader) ?? '') ?? -1;
  @override
  set contentLength(int length) => set(HttpHeaders.contentLengthHeader, length);
  @override
  ContentType? get contentType => switch (value(HttpHeaders.contentTypeHeader)) {
    final type? => ContentType.parse(type),
    null => null,
  };
  @override
  set contentType(ContentType? type) =>
    type == null ? removeAll(HttpHeaders.contentTypeHeader) : set(HttpHeaders.contentTypeHeader, type);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

extension on web.Headers {
  external void forEach(JSFunction callback);
}
