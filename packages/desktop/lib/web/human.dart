// Cloudflare Turnstile in the page: the web app shows the widget itself, where
// the installed apps load listenjar.com's page for it. It sits at the top of
// the page, in the middle, and shows only when Cloudflare wants a press.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import '../config.dart';

// The widget "listenjar.com sign-up" (the monorepo's terraform/turnstile.tf),
// and Cloudflare's test key that always passes, for the dev servers.
const _siteKey = '0x4AAAAAAGXF02wzdlIZtNfv';
const _testKey = '1x00000000000000000000AA';

extension type _Turnstile._(JSObject _) implements JSObject {
  // Its answer, the widget's id, isn't relied on: it has come back empty for
  // a widget that then showed. The container names the widget as well.
  external JSAny? render(web.Element container, JSObject options);
  external void remove(web.Element container);
}

@JS('turnstile')
external _Turnstile? get _turnstile;

Future<void>? _loading;

Future<void> _load() => _loading ??= () async {
  if (_turnstile != null) return;
  final loaded = Completer<void>();
  final script = web.HTMLScriptElement()
    ..src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit'
    ..onload = ((web.Event _) => loaded.complete()).toJS
    ..onerror = ((web.Event _) => loaded.completeError(StateError('Turnstile didn’t load'))).toJS;
  web.document.head!.append(script);
  await loaded.future;
}().onError((Object e, StackTrace stack) {
  _loading = null;
  Error.throwWithStackTrace(e, stack);
});

/// A token saying a person is here, good once and for five minutes; null when
/// Cloudflare couldn't say within [timeout].
Future<String?> humanToken({Duration timeout = const Duration(seconds: 60)}) async {
  try {
    await _load();
  } catch (_) {
    return null;
  }
  // Top and centre, over the app: it can't be missed when it wants a press.
  final container = web.HTMLDivElement()
    ..style.position = 'fixed'
    ..style.top = '16px'
    ..style.left = '50%'
    ..style.transform = 'translateX(-50%)'
    ..style.zIndex = '2147483647';
  web.document.body!.append(container);
  final answered = Completer<String?>();
  final options = JSObject()
    ..['sitekey'] = (currentConfig().api.host == 'api.listenjar.com' ? _siteKey : _testKey).toJS
    ..['appearance'] = 'interaction-only'.toJS
    ..['callback'] = ((JSString token) {
      if (!answered.isCompleted) answered.complete(token.toDart);
    }).toJS
    ..['error-callback'] = ((JSAny? _) {
      if (!answered.isCompleted) answered.complete(null);
      return true.toJS;
    }).toJS;
  final turnstile = _turnstile!;
  try {
    turnstile.render(container, options);
    return await answered.future.timeout(timeout, onTimeout: () => null);
  } catch (_) {
    return null;
  } finally {
    try {
      turnstile.remove(container);
    } catch (_) {
      // Never drawn.
    }
    container.remove();
  }
}
