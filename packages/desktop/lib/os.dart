// dart:io's Platform, which also answers in a browser: there the app is on
// none of the systems it has a build for, whatever the browser runs on.
import 'dart:async';
import 'dart:io' as io;
import 'dart:isolate';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show kIsWeb;

abstract final class Platform {
  static bool get isAndroid => !kIsWeb && io.Platform.isAndroid;
  static bool get isIOS => !kIsWeb && io.Platform.isIOS;
  static bool get isMacOS => !kIsWeb && io.Platform.isMacOS;
  static bool get isLinux => !kIsWeb && io.Platform.isLinux;
  static bool get isWindows => !kIsWeb && io.Platform.isWindows;
  static String get operatingSystem => kIsWeb ? 'web' : io.Platform.operatingSystem;
  static String get operatingSystemVersion => kIsWeb ? '' : io.Platform.operatingSystemVersion;
  static String get resolvedExecutable => kIsWeb ? '' : io.Platform.resolvedExecutable;
  static String get localeName => kIsWeb ? PlatformDispatcher.instance.locale.toLanguageTag() : io.Platform.localeName;
  static Map<String, String> get environment => kIsWeb ? const {} : io.Platform.environment;
}

/// Runs [work] off the UI's thread, as Isolate.run does; in a browser, which
/// gives the app no other thread, on it, after this turn of the event loop.
Future<R> offThread<R>(FutureOr<R> Function() work) => kIsWeb ? Future(work) : Isolate.run(work);
