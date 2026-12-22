// The Mac app as the listenjar monorepo's apps/web/screens shoots it, driven
// through `ext.listenjar.control` and `ext.listenjar.screenshot` (log.dart):
// `flutter run -d macos -t test_driver/screenshots.dart`. A debug build with a
// library, settings and sign-in of its own, in a folder of the one the
// developer's debug build keeps, so a run starts empty and leaves the
// developer's library alone; and with no DEBUG ribbon.
import 'dart:io';

import 'package:desktop/main.dart' as app;
import 'package:flutter/widgets.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

Future<void> main(List<String> arguments) async {
  WidgetsApp.debugAllowBannerOverride = false;
  PathProviderPlatform.instance = _Apart(PathProviderPlatform.instance);
  await app.main(arguments);
}

final class _Apart extends PathProviderPlatform {
  _Apart(this._real);
  final PathProviderPlatform _real;

  Future<String?> _in(Future<String?> path) async => switch (await path) {
    final path? => (await Directory('$path/screenshots').create(recursive: true)).path,
    null => null,
  };

  @override
  Future<String?> getApplicationSupportPath() => _in(_real.getApplicationSupportPath());
  @override
  Future<String?> getApplicationCachePath() => _in(_real.getApplicationCachePath());
  @override
  Future<String?> getApplicationDocumentsPath() => _in(_real.getApplicationDocumentsPath());
  @override
  Future<String?> getTemporaryPath() => _in(_real.getTemporaryPath());
  @override
  Future<String?> getLibraryPath() => _real.getLibraryPath();
  @override
  Future<String?> getDownloadsPath() => _real.getDownloadsPath();
}
