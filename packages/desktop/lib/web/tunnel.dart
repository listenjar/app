// The way out for requests a browser may not make itself: libcurl.js (curl
// and mbedTLS as WebAssembly, served beside the app as its own files) over
// the backend's Wisp tunnel. TLS ends in this page, so the tunnel sees
// addresses and ciphertext, never what's asked or answered.
import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import '../config.dart';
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

/// Privacy-safe tunnel health snapshot for kaput diagnostics.
Map<String, Object?> tunnelDiagnostics() => {
  'tunnelOpen': _libcurl != null && _opening != null,
  'tunnelOpens': _opens,
  'tunnelFailures': _failures,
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
