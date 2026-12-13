// The YouTube.js engine in a browser, standing in for engine.dart: the
// browser's own JavaScript engine runs YouTube.js, so there is no QuickJS. A
// web worker (native/worker.js, served with the page as youtubei/worker.js
// beside host.js, the bundle and bindings.js) owns every JavaScript value;
// this is the owner's side, as engine.dart's first half is: calls go in,
// fetches and the cache come back to the caller's [Fetch] and files.
//
// A cancelled call completes with the token's exception at once and its
// fetches are cancelled; the JavaScript already running for it runs on, and
// what it answers is dropped.
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:meta/meta.dart';
import 'package:web/web.dart' as web;

import 'fetch.dart';
import 'utils.dart';

/// Where YouTube.js's log lines go: [level] is `error`, `warning`, `info` or
/// `debug`.
typedef YouTubeiLog = void Function(String level, String message);

/// The YouTube.js bundles a runtime can evaluate. A browser runs the one the
/// page serves, and takes no other.
abstract final class Bundle {
  /// The contract between host.js and bindings.js and the bundle.
  static const abi = 1;

  /// Unknown here: the page's bundle is whatever was deployed with it.
  static int get sequence => 0;
}

/// A bundle that failed to evaluate.
final class BundleError extends StateError {
  BundleError(super.message);
}

@JS('listenjarAssets')
external JSString? get _assets;

extension type _Message._(JSObject _) implements JSObject {
  external String get type;
  external int get id;
  external String? get kind;
  external JSObject? get fields;
  external String? get result;
  external String? get level;
  external String? get message;
}

/// A running engine, behind one Innertube: call into it with [callYouTubei],
/// stop it with [closeYouTubei].
@internal
final class YouTubei {
  YouTubei._(this._fetch, this._log, this._worker);

  final Fetch _fetch;
  final YouTubeiLog? _log;
  final web.Worker _worker;
  final _calls = <int, ({CancellableCompleter<Object?> completer, StackTrace stack})>{};
  final _asks = <int, ({int call, CancellationToken token})>{};
  final _hostErrors = <int, Object>{};
  var _nextCall = 0;
  var _nextHostError = 0;
  var _closing = false;
  var _terminated = false;
  final _exited = Completer<void>();
  final _released = <int>[];
}

/// Releases a live YouTube.js object's handle once [owner], the Dart object
/// standing for it, is collected.
@internal
void retainHandle(YouTubei yt, Object owner, int handle) => _handles.attach(owner, (yt, handle));

final _handles = Finalizer<(YouTubei, int)>((h) {
  final (yt, handle) = h;
  if (yt._closing) return;
  yt._released.add(handle);
  if (yt._released.length > 1) return;
  scheduleMicrotask(() {
    final handles = [...yt._released];
    yt._released.clear();
    if (yt._closing) return;
    unawaited(callYouTubei(yt, '__bridge.release', handles).then<void>((_) {}, onError: (_) {}));
  });
});

/// Starts an engine: a worker evaluates the page's YouTube.js. [bundle] is
/// ignored: a browser runs what its page serves. [log] receives YouTube.js's
/// log lines.
@internal
Future<YouTubei> startYouTubei(Fetch fetch, {Uint8List? bundle, CancellationToken? token, YouTubeiLog? log}) async {
  token?.throwIfCancelled();
  // A deployed build keeps the scripts in a folder named after what is in
  // it, which the page names in `listenjarAssets`.
  // From the page's base (its <base href>), not its address, which may be
  // any of the app's own, deep in the site.
  final base = Uri.parse(web.document.baseURI);
  final worker = web.Worker('${base.resolve('${_assets?.toDart ?? ''}youtubei/worker.js')}'.toJS);
  final yt = YouTubei._(fetch, log, worker);
  final ready = CancellableCompleter<void>(token, onCancel: () => worker.terminate());
  worker.onmessage = ((web.MessageEvent event) => _onMessage(yt, event.data as _Message, ready)).toJS;
  worker.onerror = ((web.Event event) {
    final message = event.isA<web.ErrorEvent>() ? (event as web.ErrorEvent).message : 'the worker failed';
    if (!ready.isCompleted) return ready.completeError(BundleError('evaluate YouTube.js: $message'));
    for (final id in yt._calls.keys.toList()) {
      _complete(yt, id, {'error': {'message': message}});
    }
    if (yt._closing) _terminate(yt);
  }).toJS;
  try {
    await ready.future;
  } catch (_) {
    worker.terminate();
    rethrow;
  }
  return yt;
}

/// Stops accepting calls, waits for accepted ones to finish, then ends the
/// worker. Cancel the calls' tokens to stop them sooner.
@internal
Future<void> closeYouTubei(YouTubei yt) async {
  if (!yt._closing) {
    yt._closing = true;
    if (yt._calls.isEmpty) _terminate(yt);
  }
  await yt._exited.future;
}

void _terminate(YouTubei yt) {
  if (yt._terminated) return;
  yt._terminated = true;
  for (final id in yt._calls.keys.toList()) {
    _complete(yt, id, {'error': {'message': 'YouTube runtime stopped before completing the operation'}});
  }
  for (final ask in yt._asks.values) {
    ask.token.cancel();
  }
  yt._asks.clear();
  yt._worker
    ..postMessage({'type': 'close'}.jsify())
    ..terminate();
  if (!yt._exited.isCompleted) yt._exited.complete();
}

/// Calls `expression(args)` in YouTube.js and returns its JSON value.
@internal
Future<Object?> callYouTubei(YouTubei yt, String expression, Object? args, {CancellationToken? token}) async {
  if (yt._closing) throw StateError('YouTube runtime closed');
  token?.throwIfCancelled();
  final id = ++yt._nextCall;
  final completer = CancellableCompleter<Object?>(token, onCancel: () => _cancelCall(yt, id));
  yt._calls[id] = (completer: completer, stack: StackTrace.current);
  yt._worker.postMessage({'type': 'invoke', 'id': id, 'expression': expression, 'args': jsonEncode(args)}.jsify());
  return completer.future;
}

void _cancelCall(YouTubei yt, int id) {
  if (yt._calls.remove(id) == null) return;
  for (final ask in yt._asks.values) {
    if (ask.call == id) ask.token.cancel();
  }
  if (yt._closing && yt._calls.isEmpty) _terminate(yt);
}

void _onMessage(YouTubei yt, _Message message, CancellableCompleter<void> ready) {
  switch (message.type) {
    case 'ready':
      if (!ready.isCompleted) ready.complete();
    case 'loadFailed':
      if (!ready.isCompleted) ready.completeError(BundleError('evaluate YouTube.js: ${message.message}'));
    case 'ask':
      unawaited(_runAsk(yt, message.id, message.kind!, (message.fields.dartify()! as Map).cast<String, Object?>()));
    case 'log':
      yt._log?.call(message.level!, message.message!);
    case 'done':
      _complete(yt, message.id, (jsonDecode(message.result!) as Map).cast<String, Object?>());
  }
}

void _complete(YouTubei yt, int id, Map<String, Object?> result) {
  final call = yt._calls.remove(id);
  if (call == null) return;
  final (:completer, :stack) = call;
  final error = (result['error'] as Map?)?.cast<String, Object?>();
  if (error == null) {
    completer.complete(result['value']);
  } else {
    final cause = switch (error['host_error']) {
      final num key when key > 0 => yt._hostErrors.remove(key.toInt()),
      _ => null,
    };
    completer.completeError(
      InnertubeError(
        error['message'] as String? ?? 'YouTube.js failed',
        error['info'],
        name: error['name'] as String? ?? 'Error',
        stack: error['stack'] as String?,
        cause: cause,
      ),
      stack,
    );
  }
  if (yt._closing && yt._calls.isEmpty) _terminate(yt);
}

/// Answers what JavaScript asked of the page: a fetch through the caller's
/// transport, or the cache. The worker doesn't say which call asked, so an
/// ask is cancelled only when the engine closes.
Future<void> _runAsk(YouTubei yt, int id, String kind, Map<String, Object?> fields) async {
  final token = CancellationToken();
  yt._asks[id] = (call: 0, token: token);
  void answer(Map<String, Object?> json, Uint8List? bytes) {
    if (yt._terminated) return;
    yt._worker.postMessage({'type': 'answer', 'json': jsonEncode(json)}.jsify()! as JSObject
      ..setBytes(bytes));
  }

  try {
    final (Object? value, Uint8List? bytes) = switch (kind) {
      'fetch' => await _fetchAsk(yt, fields['request']! as Map, token),
      'cacheGet' || 'cacheSet' || 'cacheRemove' => await _cacheAsk(kind, fields),
      _ => throw UnsupportedError('unknown ask $kind'),
    };
    token.throwIfCancelled();
    answer({'id': id, 'value': value}, bytes);
  } catch (error) {
    final key = ++yt._nextHostError;
    yt._hostErrors[key] = error;
    answer({
      'id': id,
      'error': {'message': '$error', 'host_error': key},
    }, null);
  } finally {
    yt._asks.remove(id);
  }
}

extension on JSObject {
  external set bytes(JSArrayBuffer? bytes);

  /// The answer's body: its own buffer, which the worker takes.
  void setBytes(Uint8List? body) {
    if (body != null) bytes = Uint8List.fromList(body).buffer.toJS;
  }
}

Future<(Object?, Uint8List?)> _fetchAsk(YouTubei yt, Map request, CancellationToken token) async {
  final response = await yt._fetch(FetchRequest(
    url: request['url'] as String,
    method: request['method'] as String,
    headers: [for (final h in request['headers'] as List) ((h as List)[0] as String, h[1] as String)],
    body: switch (request['body']) {
      final String body => base64.decode(body),
      _ => null,
    },
  ), token);
  return (
    {
      'url': response.url,
      'status': response.status,
      'headers': [for (final (k, v) in response.headers) [k, v]],
    },
    response.body,
  );
}

/// Platform's Cache in JavaScript, answered by [UniversalCache]'s files.
Future<(Object?, Uint8List?)> _cacheAsk(String kind, Map<String, Object?> fields) async {
  final directory = fields['directory']! as String;
  final key = fields['key']! as String;
  switch (kind) {
    case 'cacheGet':
      return (null, await cacheGet(directory, key));
    case 'cacheSet':
      await cacheSet(directory, key, base64.decode(fields['data']! as String));
    case 'cacheRemove':
      await cacheRemove(directory, key);
  }
  return (null, null);
}
