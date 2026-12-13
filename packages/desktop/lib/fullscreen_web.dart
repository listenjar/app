// Display full screen in a browser: the Fullscreen API (fullscreen.dart is
// the native platforms'). Must be called synchronously from a user gesture
// (click, double-click, key press) so Safari and Firefox allow it.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:web/web.dart' as web;

import 'log.dart';

final _log = Logger('fullscreen');

bool _isFullscreen() =>
    (web.document.has('fullscreenElement') && web.document.fullscreenElement != null) ||
    (web.document.has('webkitFullscreenElement') &&
        web.document.getProperty<JSAny?>('webkitFullscreenElement'.toJS) != null);

bool _webkitFullscreenEnabled() {
  if (!web.document.has('webkitFullscreenEnabled')) return true;
  final value = web.document.getProperty<JSAny?>('webkitFullscreenEnabled'.toJS);
  return value == null || (value.isA<JSBoolean>() && (value as JSBoolean).toDart);
}

bool _canRequest(web.Element root) =>
    (root.has('requestFullscreen') && (!web.document.has('fullscreenEnabled') || web.document.fullscreenEnabled)) ||
    (root.has('webkitRequestFullscreen') && _webkitFullscreenEnabled());

JSPromise<JSAny?>? _request(web.Element root) {
  if (root.has('requestFullscreen')) return root.requestFullscreen();
  if (root.has('webkitRequestFullscreen')) {
    final result = root.callMethod<JSAny?>('webkitRequestFullscreen'.toJS);
    if (result.isA<JSPromise>()) return result as JSPromise<JSAny?>;
  }
  return null;
}

void _exitSafely() {
  try {
    JSPromise<JSAny?>? result;
    if (web.document.has('exitFullscreen')) {
      result = web.document.exitFullscreen();
    } else if (web.document.has('webkitExitFullscreen')) {
      final raw = web.document.callMethod<JSAny?>('webkitExitFullscreen'.toJS);
      if (raw.isA<JSPromise>()) result = raw as JSPromise<JSAny?>;
    }
    if (result != null) {
      unawaited(result.toDart.then<void>((_) {}, onError: (Object e) {
        _log.fine('Leaving browser full screen failed: $e');
      }));
    }
  } catch (e) {
    _log.fine('Leaving browser full screen failed: $e');
  }
}

/// Takes the display for the picture until the returned function is called,
/// or until the browser leaves full screen on its own (such as Escape), which
/// calls [onExited]. Calling the returned function is idempotent.
VoidCallback enterDisplayFullscreen({required VoidCallback onExited}) {
  final root = web.document.documentElement;
  if (root == null || _isFullscreen() || !_canRequest(root)) return () {};

  var active = true;
  var entered = false;
  var pending = true;
  var cleaned = false;
  Timer? fallback;

  late final JSFunction listener;

  void cleanup() {
    if (cleaned) return;
    cleaned = true;
    fallback?.cancel();
    fallback = null;
    web.document.removeEventListener('fullscreenchange', listener);
    web.document.removeEventListener('webkitfullscreenchange', listener);
  }

  listener = ((web.Event _) {
    final full = _isFullscreen();
    if (full) {
      if (!active) {
        // Left before the browser finished entering full screen: exit now.
        cleanup();
        _exitSafely();
        return;
      }
      entered = true;
    } else if (entered) {
      // Browser exited full screen (Escape key or browser UI).
      active = false;
      cleanup();
      onExited();
    }
  }).toJS;

  web.document.addEventListener('fullscreenchange', listener);
  web.document.addEventListener('webkitfullscreenchange', listener);

  try {
    final promise = _request(root);
    if (promise != null) {
      unawaited(promise.toDart.then<void>((_) {
        pending = false;
        if (!active) {
          cleanup();
          if (_isFullscreen()) _exitSafely();
        } else if (_isFullscreen()) {
          entered = true;
        }
      }, onError: (Object e) {
        pending = false;
        _log.fine('Browser declined full screen: $e');
        if (active) cleanup();
      }));
    } else {
      pending = false;
      if (_isFullscreen()) entered = true;
    }
  } catch (e) {
    pending = false;
    _log.fine('Browser declined full screen: $e');
    cleanup();
    return () {};
  }

  return () {
    if (!active) return;
    active = false;
    if (_isFullscreen()) {
      cleanup();
      _exitSafely();
    } else if (!pending) {
      cleanup();
    } else {
      // Still waiting for requestFullscreen() to settle: keep the listener so
      // we exit immediately if it succeeds, with a cap so it never leaks.
      fallback ??= Timer(const Duration(seconds: 3), () {
        pending = false;
        cleanup();
        if (_isFullscreen()) _exitSafely();
      });
    }
  };
}
