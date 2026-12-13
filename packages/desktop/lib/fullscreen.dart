// Display full screen on native platforms (fullscreen_web.dart is a browser's):
// a computer's window fills the screen; a phone or tablet hides its system bars.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:nativeapi_flutter/nativeapi_flutter.dart'
    show Application, ListenerId, Window, WindowEnteredFullScreenEvent, WindowExitedFullScreenEvent, WindowManager;

import 'os.dart';

bool get _desktop => Platform.isMacOS || Platform.isWindows || Platform.isLinux;

/// Takes the display for the picture until the returned function is called,
/// or until the window leaves full screen by its own button or menu, which
/// calls [onExited]. Calling the returned function is idempotent.
VoidCallback enterDisplayFullscreen({required VoidCallback onExited}) {
  if (Platform.environment.containsKey('FLUTTER_TEST')) return () {};
  if (!_desktop) {
    var active = true;
    unawaited(Future(() async {
      if (!active) return;
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }));
    return () {
      if (!active) return;
      active = false;
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    };
  }

  var active = true;
  var entering = false;
  var entered = false;
  Window? window;
  ListenerId? listener;
  Timer? fallback;

  void unlisten() {
    fallback?.cancel();
    fallback = null;
    final w = window;
    final id = listener;
    listener = null;
    if (w != null && id != null) w.removeListener(id);
  }

  void exitNow(Window w) {
    // Next turn: the window resizes synchronously and tells Flutter while
    // Navigator may still be mid-transition or disposing.
    Timer.run(() {
      if (w.isFullScreen) w.isFullScreen = false;
    });
  }

  // Defer off the current turn: the window resizes synchronously and tells
  // Flutter so before `isFullScreen = true` returns.
  unawaited(Future(() {
    if (!active) return;
    final w = Application.instance.getPrimaryWindow() ?? WindowManager.instance.getCurrent();
    // One that was full already stays so.
    if (w == null || w.isFullScreen) return;
    window = w;
    entering = true;
    listener = w.addListener((event) {
      if (event is WindowEnteredFullScreenEvent) {
        entering = false;
        if (!active) {
          // Left while macOS/Linux was still animating into full screen: exit now.
          unlisten();
          exitNow(w);
        } else {
          entered = true;
        }
      } else if (event is WindowExitedFullScreenEvent) {
        entering = false;
        unlisten();
        if (active && entered) {
          active = false;
          onExited();
        }
      }
    });
    w.isFullScreen = true;
    // On platforms whose fullscreen switch completes synchronously, mark it now.
    if (!Platform.isMacOS && w.isFullScreen) {
      entering = false;
      entered = true;
    }
  }));

  return () {
    if (!active) return;
    active = false;
    final w = window;
    if (w == null) return;
    if (Platform.isMacOS && entering) {
      // AppKit ignores `toggleFullScreen:` while an enter transition is still
      // running; wait for WindowEnteredFullScreenEvent, with a safety cap so
      // the listener never leaks if macOS cancels the transition.
      fallback ??= Timer(const Duration(seconds: 3), () {
        entering = false;
        unlisten();
        if (w.isFullScreen) exitNow(w);
      });
      return;
    }
    unlisten();
    if (w.isFullScreen) exitNow(w);
  };
}
