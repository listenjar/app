// The way out for requests a browser may not make itself: libcurl.js (curl
// and mbedTLS as WebAssembly, served beside the app as its own files) over
// the backend's Wisp tunnel. TLS ends in this page, so the tunnel sees
// addresses and ciphertext, never what's asked or answered.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../config.dart';
import '../net.dart' show silence;
import '../playback_diagnostics.dart';
import 'assets.dart';

extension type Tunnel._(JSObject _) implements JSObject {
  external JSPromise<web.Response> fetch(JSString url, web.RequestInit init);
  /// Nothing, not a promise, once the WebAssembly is loaded: only the first
  /// call loads it.
  // ignore: non_constant_identifier_names
  external JSPromise<JSAny?>? load_wasm(JSString url);
  // ignore: non_constant_identifier_names
  external void set_websocket(JSString url);
  // ignore: non_constant_identifier_names
  external JSString get_error_string(JSNumber code);
  // ignore: non_constant_identifier_names
  external JSString get websocket_url;
  external JSObject get wisp;
}

/// The one connection to the tunnel, which every stream shares.
extension type _Connection._(web.EventTarget _) implements web.EventTarget {
  external web.WebSocket get ws;

  /// By number.
  // ignore: non_constant_identifier_names
  external JSObject get active_streams;
  // ignore: non_constant_identifier_names
  external void on_ws_close();
  // ignore: non_constant_identifier_names
  external void close_stream(_Stream stream, JSNumber reason);
}

/// A connection the tunnel made to a host, which curl speaks to it over.
extension type _Stream._(web.EventTarget _) implements web.EventTarget {
  external JSString get hostname;
  external void close(JSNumber reason);
}

extension type _Module._(JSObject _) implements JSObject {
  external Tunnel get libcurl;
}

Tunnel? _libcurl;

/// A pass for the backend's tunnel: a path segment of its address, taken
/// until [expiresAt].
typedef TunnelPass = ({String pass, DateTime expiresAt});

/// The pass the backend's tunnel asks for, when it asks for one. Null in
/// development, where it asks for none.
Future<TunnelPass?> Function() tunnelPass = () async => null;

/// How long before its pass runs out the tunnel takes another.
const passSpare = Duration(hours: 1);

Future<Tunnel>? _opening;
DateTime? _opened;
int _opens = 0;
int _failures = 0;
int _drops = 0;
String? _lastError;
DateTime? _lastErrorAt;

/// A request through the tunnel failed. When the tunnel has been open a
/// while its pass may be the reason (it ran out): the next request opens it
/// again, with another if it did.
void tunnelFailed([String? error]) {
  _failures++;
  if (error != null && error.isNotEmpty) {
    _lastError = error;
    _lastErrorAt = DateTime.now();
  }
  recordPlaybackEvent('tunnel.fail${error == null ? '' : ' $error'}');
  final opened = _opened;
  if (opened != null && DateTime.now().difference(opened) > const Duration(minutes: 1)) _opening = null;
}

/// How long a request waits for the far end before the tunnel itself is asked
/// for an answer, and how long that may take.
const tunnelQuiet = Duration(seconds: 3);
const _tunnelAnswers = Duration(seconds: 5);

/// A Wisp CONNECT that says nowhere to connect to: the tunnel closes that
/// stream at once, which nothing else here has the number of.
final _ping = Uint8List.fromList(const [1, 0xff, 0xff, 0xff, 0xff]).toJS;
Future<void>? _doubting;

/// Asks the tunnel for an answer, and closes a connection that gives none, so
/// the next request opens another. One that dies without a word (the computer
/// slept, or changed networks) stays open to the browser for minutes, and
/// every request shares it: each would wait on it in turn.
Future<void> doubtTunnel() => _doubting ??= _doubt().whenComplete(() => _doubting = null);

_Connection? get _connection => switch (_libcurl) {
  // By the tunnel's address.
  final curl? => curl.wisp.getProperty<JSObject>('wisp_connections'.toJS).getProperty<JSObject?>(curl.websocket_url) as _Connection?,
  null => null,
};

Future<void> _doubt() async {
  final connection = _connection;
  if (connection == null) return;
  final ws = connection.ws;
  final heard = Completer<void>();
  final hear = ((web.Event _) {
    if (!heard.isCompleted) heard.complete();
  }).toJS;
  // Whatever comes will do: its first word, if it's still opening.
  ws.addEventListener('message', hear);
  try {
    if (ws.readyState == web.WebSocket.OPEN) ws.send(_ping);
    await heard.future.timeout(_tunnelAnswers);
  } on TimeoutException {
    // Closed meanwhile, and libcurl.js knows.
    if (ws.readyState > web.WebSocket.OPEN) return;
    _drops++;
    recordPlaybackEvent('tunnel.drop #$_drops');
    // As libcurl.js does once the browser says it's closed: its streams end,
    // and it's forgotten. What the browser says of it later would have the
    // next one forgotten too.
    connection
      ..on_ws_close()
      ..dispatchEvent(web.Event('close'))
      ..setProperty('dispatchEvent'.toJS, ((web.Event _) => true).toJS);
    ws.close();
  } finally {
    ws.removeEventListener('message', hear);
  }
}

/// Listens to the connections to [host] that a request waits on.
final class _Hush {
  _Hush(String host) {
    final connection = _connection;
    if (connection == null) return;
    final streams = connection.active_streams;
    for (final number in (globalContext['Object']! as JSObject).callMethod<JSArray<JSString>>('keys'.toJS, streams).toDart) {
      final stream = streams.getProperty<_Stream>(number);
      if (stream.hostname.toDart != host) continue;
      stream.addEventListener('message', _hear);
      _streams.add((connection, stream));
    }
  }

  final _streams = <(_Connection, _Stream)>[];
  bool _spoke = false;
  late final _hear = ((web.Event _) => _spoke = true).toJS;

  /// The request is over. [givenUp] on, with not a word on them, they are
  /// dead: curl would send the host's next requests down the same HTTP/2
  /// connection, so they're closed, and it opens another.
  void end({required bool givenUp}) {
    for (final (connection, stream) in _streams) {
      stream.removeEventListener('message', _hear);
      if (!givenUp || _spoke) continue;
      recordPlaybackEvent('tunnel.hang_up');
      stream.close(_voluntary);
      connection.close_stream(stream, _networkError);
    }
  }

  // Why a stream closes, as Wisp numbers it.
  static final _voluntary = 0x02.toJS;
  static final _networkError = 0x03.toJS;
}

/// [answer] of [host] through the tunnel, both of which are doubted while
/// nothing comes.
Future<T> tunnelled<T>(String host, Future<T> answer) {
  final waited = Stopwatch()..start();
  _Hush? hush;
  final quiet = Timer.periodic(tunnelQuiet, (_) {
    hush ??= _Hush(host);
    unawaited(doubtTunnel());
  });
  return answer.whenComplete(() {
    quiet.cancel();
    hush?.end(givenUp: waited.elapsed > silence - tunnelQuiet);
  });
}

/// Privacy-safe tunnel health snapshot for kaput diagnostics.
Map<String, Object?> tunnelDiagnostics() => {
  'tunnelOpen': _libcurl != null && _opening != null,
  'tunnelOpens': _opens,
  'tunnelFailures': _failures,
  'tunnelDrops': _drops,
  if (_lastError != null) 'lastTunnelError': _lastError,
  if (_lastErrorAt != null) 'sinceTunnelErrorMs': DateTime.now().difference(_lastErrorAt!).inMilliseconds,
};

/// libcurl.js, loaded and pointed at the tunnel; loading starts with the
/// first call, and a failed load is tried again by the next.
Future<Tunnel> tunnel() => _opening ??= _open().onError((Object e, StackTrace stack) {
  _opening = null;
  tunnelFailed(describe(e));
  Error.throwWithStackTrace(e, stack);
});

Future<Tunnel> _open() async {
  final module = await importModule('${assetUrl('libcurl.mjs')}'.toJS).toDart as _Module;
  final curl = module.libcurl;
  // Opened again (its pass ran out, or the first open failed after loading),
  // libcurl.js is loaded already.
  await curl.load_wasm('${assetUrl('libcurl.wasm')}'.toJS)?.toDart;
  final api = currentConfig().api;
  final pass = await tunnelPass();
  curl.set_websocket('${api.replace(scheme: api.isScheme('https') ? 'wss' : 'ws', path: '/wisp/${pass == null ? '' : '${pass.pass}/'}')}'.toJS);
  _opened = DateTime.now();
  _opens++;
  recordPlaybackEvent('tunnel.open #$_opens');
  // Its next connections carry another pass before this one runs out.
  if (pass != null) Timer(pass.expiresAt.difference(DateTime.now()) - passSpare, () => _opening = null);
  return _libcurl = curl;
}

/// What a failed request says, with curl's own words for its error codes.
String describe(Object error) {
  final text = '$error';
  final code = RegExp(r'error code:? (\d+)').firstMatch(text)?.group(1);
  final curl = _libcurl;
  if (code == null || curl == null) return text;
  return '$text: ${curl.get_error_string(int.parse(code).toJS).toDart}';
}
