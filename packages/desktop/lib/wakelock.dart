// Keeps the screen on while a video plays full screen (watch_view.dart),
// through each runner's `listenjar/wakelock`: a power assertion on a Mac
// (macos/Runner/AppDelegate.swift), the idle timer on iOS
// (ios/Runner/AppDelegate.swift), FLAG_KEEP_SCREEN_ON on Android
// (MainActivity.kt), SetThreadExecutionState on Windows
// (windows/runner/flutter_window.cpp) and the session's idle inhibitor on
// Linux (linux/runner/my_application.cc). Each holds one lock however often
// it's asked. wakelock_web.dart is a browser's.
import 'package:flutter/services.dart';

import 'log.dart';

const _channel = MethodChannel('listenjar/wakelock');
final _log = Logger('wakelock');

/// Keeps the screen on, or lets it sleep again. Without a runner, as in the
/// UI tests, the screen sleeps as it would.
Future<void> keepScreenOn(bool on) async {
  try {
    await _channel.invokeMethod<void>('keep', on);
  } on MissingPluginException catch (e) {
    _log.fine('No runner keeps the screen on: $e');
  } on PlatformException catch (e) {
    _log.fine('The screen isn’t kept on: $e');
  }
}
