// Gives what the system draws around the app the app's own mode: the title bar,
// the menus and sheets that are the system's, and the ground a window opens on.
// Each runner's `listenjar/appearance` does it: NSApp's appearance on a Mac
// (macos/Runner/MainFlutterWindow.swift), the window's style on iOS
// (ios/Runner/SceneDelegate.swift), the app's night mode on Android 12 and
// later (MainActivity.kt), and the title bar on Windows
// (windows/runner/flutter_window.cpp) and Linux
// (linux/runner/my_application.cc). appearance_web.dart is a browser's.
import 'package:flutter/services.dart';

import 'library.dart' show Appearance;
import 'log.dart';

const _channel = MethodChannel('listenjar/appearance');
final _log = Logger('appearance');

/// Says which [appearance] was chosen, and whether the app [isDark] with it.
/// Without a runner that knows, as in the UI tests and under a patch of an
/// older build, the system's parts stay as the system has them.
Future<void> dressWindow(Appearance appearance, {required bool isDark}) async {
  try {
    await _channel.invokeMethod<void>('set', {'appearance': appearance.name, 'dark': isDark});
  } on MissingPluginException catch (e) {
    _log.fine('No runner dresses the window: $e');
  } on PlatformException catch (e) {
    _log.fine('The window isn’t dressed: $e');
  }
}
