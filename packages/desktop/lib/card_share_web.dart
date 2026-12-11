// Shares links in a browser: calls Web Share API (`navigator.share`) directly
// without breaking transient user activation or tripping dart2wasm
// JS-exception checks, and falls back cleanly to copying the link when the
// browser lacks Web Share.
import 'dart:async' show Completer;
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

bool _hasFunction(JSObject target, String name) =>
  target.has(name) && target[name].isA<JSFunction>();

bool _isAbortError(JSAny? error) {
  if (error != null && error.isA<JSObject>()) {
    final obj = error as JSObject;
    if (obj.has('name')) {
      final name = obj['name'];
      if (name.isA<JSString>() && (name as JSString).toDart == 'AbortError') return true;
    }
  }
  return '$error'.contains('AbortError');
}

/// Calls `navigator.share(data)` without dart2wasm exception-matching pitfalls.
/// Returns `'ok'`, `'aborted'`, or `'failed'`.
Future<String> _webShare(web.Navigator nav, web.ShareData data) {
  final done = Completer<String>();
  try {
    final promise = nav.share(data);
    promise.callMethod(
      'then'.toJS,
      ((JSAny? _) {
        if (!done.isCompleted) done.complete('ok');
      }).toJS,
      ((JSAny? err) {
        if (!done.isCompleted) done.complete(_isAbortError(err) ? 'aborted' : 'failed');
      }).toJS,
    );
  } catch (_) {
    if (!done.isCompleted) done.complete('failed');
  }
  return done.future;
}

Future<bool> _copyFallback(String text) async {
  try {
    await Clipboard.setData(ClipboardData(text: text));
    return true;
  } catch (_) {
    final body = web.document.body;
    if (body == null) return false;
    final area = web.document.createElement('textarea') as web.HTMLTextAreaElement
      ..value = text
      ..readOnly = true;
    area.style
      ..position = 'fixed'
      ..opacity = '0'
      ..pointerEvents = 'none';
    body.appendChild(area);
    area.focus();
    area.select();
    try {
      return web.document.execCommand('copy');
    } catch (_) {
      return false;
    } finally {
      area.remove();
    }
  }
}

/// Shares [url] via the browser's native Web Share sheet when supported, or
/// copies it to the clipboard and returns `'Link copied.'`.
Future<String?> sharePlatformLink(
  BuildContext context,
  String url, {
  String? title,
}) async {
  final nav = web.window.navigator;
  if (_hasFunction(nav, 'share')) {
    final data = title != null && title.isNotEmpty
      ? web.ShareData(url: url, title: title)
      : web.ShareData(url: url);
    var allowed = true;
    if (_hasFunction(nav, 'canShare')) {
      try {
        allowed = nav.canShare(data);
      } catch (_) {
        allowed = false;
      }
    }
    if (allowed) {
      final result = await _webShare(nav, data);
      if (result == 'ok' || result == 'aborted') return null;
    }
  }
  return await _copyFallback(url) ? 'Link copied.' : 'Couldn’t copy the link.';
}
