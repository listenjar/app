// Keeps the screen on while a video plays full screen, in a browser: the
// Screen Wake Lock API (wakelock.dart is the runners'). A browser lets the
// lock go when the tab is hidden, so it's asked for again when the tab is
// back. Where there's no such API, the screen sleeps as it would.
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

import 'log.dart';

final _log = Logger('wakelock');

bool _wanted = false;
web.WakeLockSentinel? _lock;
bool _asking = false;
bool _watching = false;

/// Keeps the screen on, or lets it sleep again.
Future<void> keepScreenOn(bool on) async {
  // Not in an insecure page, nor in a browser without it.
  if (!web.window.navigator.has('wakeLock')) return;
  _wanted = on;
  if (!_watching) {
    _watching = true;
    web.document.addEventListener('visibilitychange', ((web.Event _) => unawaited(_settle())).toJS);
  }
  await _settle();
}

/// Holds one lock while it's wanted and the tab is in sight, and lets it go
/// once it isn't wanted.
Future<void> _settle() async {
  if (!_wanted) return _release();
  if (_asking || web.document.visibilityState != 'visible' || _lock?.released == false) return;
  _asking = true;
  try {
    _lock = await web.window.navigator.wakeLock.request('screen').toDart;
  } catch (e) {
    _log.fine('The screen isn’t kept on: $e');
  } finally {
    _asking = false;
  }
  // No longer wanted while it was asked for.
  if (!_wanted) await _release();
}

Future<void> _release() async {
  final lock = _lock;
  _lock = null;
  if (lock == null || lock.released) return;
  try {
    await lock.release().toDart;
  } catch (e) {
    _log.fine('The screen’s lock wasn’t let go: $e');
  }
}
