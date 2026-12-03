// What the browser's player plays that the app has to fetch for it (a
// YouTube stream, which only the tunnel reaches): the page's service worker
// (web/sw.js) stands where the installed apps' loopback listener does. The
// player asks for ranges of `/stream/<n>/stream.m4a` on the page's own
// origin, the worker asks here, and stream_server.dart answers as it does
// libmpv, a chunk each time the browser wants one.
import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

typedef StreamAnswer = ({int status, Map<String, String> headers, Stream<List<int>>? body});

typedef _Handler = Future<StreamAnswer> Function(String method, String? range);

extension type _Ask._(JSObject _) implements JSObject {
  external String get type;
  external String get path;
  external String get method;
  external String? get range;
}

final _handlers = <int, _Handler>{};
int _next = 0;
Future<void>? _ready;

final _path = RegExp(r'^/stream/(\d+)/');

/// Registers the service worker, if it isn't yet.
Future<void> readyStreams() => _ready ??= _listen();

/// The stream [url] names, when it's one of this page's.
int? streamKey(Uri url) => switch (_path.firstMatch(url.path)) {
  final match? when url.origin == Uri.base.origin => int.parse(match[1]!),
  _ => null,
};

/// A URL on this page's origin that [answer] answers, until [closeStream].
Future<(int, Uri)> serveStream(String extension, Future<StreamAnswer> Function(String method, String? range) answer) async {
  await readyStreams();
  final key = ++_next;
  _handlers[key] = answer;
  return (key, Uri.base.resolve('/stream/$key/stream.$extension'));
}

void closeStream(int key) => _handlers.remove(key);

/// Registers the service worker and waits until it has this page: its first
/// visit starts without one.
Future<void> _listen() async {
  final workers = web.window.navigator.serviceWorker;
  workers.onmessage = ((web.MessageEvent event) {
    final ask = event.data as _Ask;
    if (ask.type == 'stream') unawaited(_serve(ask, event.ports.toDart.first));
  }).toJS;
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
  final handler = _handlers[streamKey(Uri.base.resolve(ask.path))];
  if (handler == null) return send({'type': 'head', 'status': 404, 'headers': <String, String>{}});
  StreamIterator<List<int>>? chunks;
  try {
    final answer = await handler(ask.method, ask.range);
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
      unawaited(() async {
        try {
          if (await reading.moveNext()) {
            final bytes = Uint8List.fromList(reading.current);
            port.postMessage({'type': 'chunk'}.jsify()! as JSObject..bytes = bytes.buffer.toJS);
          } else {
            send({'type': 'done'});
            port.close();
          }
        } catch (e) {
          send({'type': 'error', 'message': '$e'});
          port.close();
        } finally {
          busy = false;
        }
      }());
    }).toJS;
  } catch (e) {
    await chunks?.cancel();
    send({'type': 'head', 'status': 502, 'headers': <String, String>{}});
  }
}

extension on JSObject {
  external set bytes(JSArrayBuffer bytes);
}
