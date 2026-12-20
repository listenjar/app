// What the browser's player plays that the app has to fetch for it (a
// YouTube stream, which only the tunnel reaches): the page's service worker
// (web/sw.js) stands where the installed apps' loopback listener does. The
// player asks for ranges of `/stream/<n>/stream.m4a` on the page's own
// origin (or first for `/stream/<n>/stream.m3u8`, a playlist of its
// segments), the worker asks here, and stream_server.dart answers as it does
// libmpv, a chunk each time the browser wants one.
import 'dart:async';
import 'dart:collection';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../log.dart';
import '../playback_diagnostics.dart';
import 'tunnel.dart';

final _log = Logger('stream');

typedef StreamAnswer = ({int status, Map<String, String> headers, Stream<List<int>>? body});

typedef _Handler = Future<StreamAnswer> Function(String file, String method, String? range);

extension type _Ask._(JSObject _) implements JSObject {
  external String get type;
  external String get path;
  external String get method;
  external String? get range;
}

final _handlers = <int, _Handler>{};
int _next = 0;
Future<void>? _ready;
int _swChanges = 0;
int _requests = 0;
int _notFound = 0;
int _serverErrors = 0;
int _chunkErrors = 0;
int _activePulls = 0;
int? _lastPullMs;
DateTime? _pullStartedAt;
DateTime? _lastChunkAt;

/// What came in the last [_recently], which tells a slow network from a stuck
/// player.
final _received = Queue<({DateTime at, int bytes})>();
const _recently = Duration(seconds: 10);

void _got(int bytes) {
  final now = _lastChunkAt = DateTime.now();
  _received.add((at: now, bytes: bytes));
  _letOld(now);
}

void _letOld(DateTime now) {
  while (_received.isNotEmpty && now.difference(_received.first.at) > _recently) {
    _received.removeFirst();
  }
}

String? _lastStreamError;

final _path = RegExp(r'^/stream/(\d+)/');

/// Registers the service worker, if it isn't yet.
Future<void> readyStreams() => _ready ??= _listen();

/// Service worker, stream bridge, and tunnel telemetry for kaput diagnostics.
Map<String, Object?> streamHostDiagnostics() {
  final controller = web.window.navigator.serviceWorker.controller;
  final now = DateTime.now();
  _letOld(now);
  final inflightMs = _pullStartedAt == null ? null : now.difference(_pullStartedAt!).inMilliseconds;
  return {
    'swController': controller?.state ?? 'none',
    'swChanges': _swChanges,
    'activeStreams': _handlers.length,
    'activePulls': _activePulls,
    'requests': _requests,
    'notFound': _notFound,
    'serverErrors': _serverErrors,
    'chunkErrors': _chunkErrors,
    'bytesLast10s': _received.fold<int>(0, (sum, r) => sum + r.bytes),
    'inflightPullMs': ?inflightMs,
    if (_lastPullMs != null) 'lastPullMs': _lastPullMs,
    if (_lastChunkAt != null) 'sinceLastChunkMs': now.difference(_lastChunkAt!).inMilliseconds,
    if (_lastStreamError != null) 'lastStreamError': _lastStreamError,
    ...tunnelDiagnostics(),
  };
}

/// Whether the browser's player gets YouTube's fragmented MP4 (its AAC sound,
/// its H.264 and AV1 pictures) as an HLS playlist of the file's segments,
/// from its segment index: Apple's player (Safari's, and every browser's on an
/// iPhone or iPad) reads every fragment of such a file before it plays any or
/// says how long it is, which it then says is twice as long (kaput #42). It
/// plays HLS itself, reading the segments it plays and no others.
final segmentsAsHls =
  web.window.navigator.vendor.startsWith('Apple') &&
  web.HTMLVideoElement().canPlayType('application/vnd.apple.mpegurl').isNotEmpty;

/// The stream [url] names, when it's one of this page's.
int? streamKey(Uri url) => switch (_path.firstMatch(url.path)) {
  final match? when url.origin == Uri.base.origin => int.parse(match[1]!),
  _ => null,
};

/// A URL on this page's origin, of [file], that [answer] answers, with what
/// it asks beside it (a playlist's segments), until [closeStream].
Future<(int, Uri)> serveStream(String file, Future<StreamAnswer> Function(String file, String method, String? range) answer) async {
  await readyStreams();
  final key = ++_next;
  _handlers[key] = answer;
  return (key, Uri.base.resolve('/stream/$key/$file'));
}

void closeStream(int key) => _handlers.remove(key);

/// Registers the service worker and waits until it has this page: its first
/// visit starts without one.
Future<void> _listen() async {
  playbackStreamSnapshot = streamHostDiagnostics;
  final workers = web.window.navigator.serviceWorker;
  workers.onmessage = ((web.MessageEvent event) {
    final ask = event.data as _Ask;
    if (ask.type == 'stream') unawaited(_serve(ask, event.ports.toDart.first));
  }).toJS;
  workers.addEventListener('controllerchange', ((web.Event _) {
    _swChanges++;
    final state = workers.controller?.state ?? 'none';
    recordPlaybackEvent('sw.controllerchange state=$state active=${_handlers.length}');
    if (_handlers.isNotEmpty && workers.controller == null) {
      _log.warning('Service worker controller lost while streaming', StateError('service worker controller lost'));
    }
  }).toJS);
  // The site's, whatever address the page opened at (addresses.dart).
  await workers.register('/sw.js'.toJS).toDart;
  await workers.ready.toDart;
  if (workers.controller != null) return;
  final taken = Completer<void>();
  workers.addEventListener('controllerchange', ((web.Event _) {
    if (!taken.isCompleted) taken.complete();
  }).toJS);
  await taken.future.timeout(const Duration(seconds: 10));
}

Future<void> _serve(_Ask ask, web.MessagePort port) async {
  void send(Map<String, Object?> message) => port.postMessage(message.jsify());
  _requests++;
  final key = streamKey(Uri.base.resolve(ask.path));
  final handler = _handlers[key];
  if (handler == null) {
    _notFound++;
    recordPlaybackEvent('sw.404 #${key ?? '?'} ${ask.method}');
    return send({'type': 'head', 'status': 404, 'headers': <String, String>{}});
  }
  StreamIterator<List<int>>? chunks;
  try {
    final answer = await handler(Uri.base.resolve(ask.path).pathSegments.last, ask.method, ask.range);
    recordPlaybackEvent('sw.req #$key ${ask.method} range=${ask.range ?? 'all'} status=${answer.status}');
    send({'type': 'head', 'status': answer.status, 'headers': answer.headers, 'body': answer.body != null});
    final body = answer.body;
    if (body == null) return;
    final reading = chunks = StreamIterator(body);
    // The browser asks for each chunk when it has room for it, so nothing is
    // fetched that it isn't about to play.
    var busy = false;
    port.onmessage = ((web.MessageEvent event) {
      final type = (event.data as _Ask).type;
      if (type == 'cancel') {
        unawaited(reading.cancel());
        port.close();
        return;
      }
      if (type != 'pull' || busy) return;
      busy = true;
      _activePulls++;
      final started = _pullStartedAt = DateTime.now();
      unawaited(() async {
        try {
          if (await reading.moveNext()) {
            final elapsed = DateTime.now().difference(started).inMilliseconds;
            _lastPullMs = elapsed;
            if (elapsed >= 5000) recordPlaybackEvent('sw.slow_pull #$key ${elapsed}ms');
            final bytes = Uint8List.fromList(reading.current);
            _got(bytes.length);
            port.postMessage({'type': 'chunk'}.jsify()! as JSObject..bytes = bytes.buffer.toJS);
          } else {
            _lastPullMs = DateTime.now().difference(started).inMilliseconds;
            send({'type': 'done'});
            port.close();
          }
        } catch (e) {
          _chunkErrors++;
          _lastStreamError = '$e';
          recordPlaybackEvent('sw.chunk_error #$key $e');
          send({'type': 'error', 'message': '$e'});
          port.close();
        } finally {
          _activePulls--;
          if (_activePulls <= 0) {
            _activePulls = 0;
            _pullStartedAt = null;
          }
          busy = false;
        }
      }());
    }).toJS;
  } catch (e, stack) {
    _serverErrors++;
    _lastStreamError = '$e';
    recordPlaybackEvent('sw.502 #$key $e');
    _log.warning('Stream host failed to answer request', e, stack);
    await chunks?.cancel();
    send({'type': 'head', 'status': 502, 'headers': <String, String>{}});
  }
}

extension on JSObject {
  external set bytes(JSArrayBuffer bytes);
}
