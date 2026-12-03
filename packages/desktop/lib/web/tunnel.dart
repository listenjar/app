// The way out for requests a browser may not make itself: libcurl.js (curl
// and mbedTLS as WebAssembly, served beside the app as its own files) over
// the backend's Wisp tunnel. TLS ends in this page, so the tunnel sees
// addresses and ciphertext, never what's asked or answered.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../config.dart';
import 'assets.dart';

extension type Tunnel._(JSObject _) implements JSObject {
  external JSPromise<web.Response> fetch(JSString url, web.RequestInit init);
  // ignore: non_constant_identifier_names
  external JSPromise<JSAny?> load_wasm(JSString url);
  // ignore: non_constant_identifier_names
  external void set_websocket(JSString url);
  // ignore: non_constant_identifier_names
  external JSString get_error_string(JSNumber code);
}

extension type _Module._(JSObject _) implements JSObject {
  external Tunnel get libcurl;
}

Tunnel? _libcurl;

/// The pass the backend's tunnel asks for, when it asks for one: a path
/// segment of its address. Null in development, where it asks for none.
Future<String?> Function() tunnelPass = () async => null;

Future<Tunnel>? _opening;
DateTime? _opened;

/// Shorter than a pass lasts, so the tunnel's next connections carry a new one.
const _passFor = Duration(hours: 20);

/// A request through the tunnel failed. When the tunnel has been open a
/// while its pass may be the reason (it ran out, or the backend restarted and
/// knows none of the old ones): the next request opens it again with another.
void tunnelFailed() {
  final opened = _opened;
  if (opened != null && DateTime.now().difference(opened) > const Duration(minutes: 1)) _opening = null;
}

/// libcurl.js, loaded and pointed at the tunnel; loading starts with the
/// first call, and a failed load is tried again by the next.
Future<Tunnel> tunnel() => _opening ??= _open().onError((Object e, StackTrace stack) {
  _opening = null;
  Error.throwWithStackTrace(e, stack);
});

Future<Tunnel> _open() async {
  final module = await importModule('${assetUrl('libcurl.mjs')}'.toJS).toDart as _Module;
  final curl = module.libcurl;
  await curl.load_wasm('${assetUrl('libcurl.wasm')}'.toJS).toDart;
  final api = currentConfig().api;
  final pass = await tunnelPass();
  curl.set_websocket('${api.replace(scheme: api.isScheme('https') ? 'wss' : 'ws', path: '/wisp/${pass == null ? '' : '$pass/'}')}'.toJS);
  _opened = DateTime.now();
  Timer(_passFor, () => _opening = null);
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
