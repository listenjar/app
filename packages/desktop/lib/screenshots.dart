// A build for the website's screenshots (`--dart-define=LISTENJAR_SCREENSHOTS=true`),
// which the listenjar monorepo's apps/web/screens drives through
// `ext.listenjar.control` and `ext.listenjar.screenshot` (log.dart): a debug
// build with a library, settings and sign-in of its own, in a folder of the
// one the developer's debug build keeps, so a run starts empty and leaves the
// developer's library alone; and with no DEBUG ribbon.
import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const screenshots = bool.fromEnvironment('LISTENJAR_SCREENSHOTS');

/// Puts what the app keeps on the device in a folder of its own, when this is
/// a [screenshots] build. Before anything asks where its files are.
void keepScreenshotsApart() {
  if (screenshots) PathProviderPlatform.instance = _Apart(PathProviderPlatform.instance);
}

/// Keeps a [screenshots] build drawing while other windows cover it: macOS
/// sends a covered window no frames, so a page or a video waits unbuilt until
/// something (a screenshot) draws it, and the script waits on it in vain.
void keepDrawingCovered() {
  if (screenshots) Timer.periodic(const Duration(milliseconds: 100), (_) => SchedulerBinding.instance.scheduleForcedFrame());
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
