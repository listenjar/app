// No APKs in a browser (apk_updates.dart): the web app is whatever the server
// has.
import 'package:flutter/foundation.dart';

typedef ApkRelease = ({String version, int build, String tag, String asset, int length, String sha256});

typedef ApkUpdateState = ({String version, bool available, bool automatic, String? status, ApkFound? found});

typedef ApkFound = ({String version, int length, String? status, bool busy, bool stops});

final apkUpdates = ValueNotifier<ApkUpdateState?>(null);

final apkOffer = ValueNotifier<ApkRelease?>(null);

Future<void> startApkUpdates() async {}

Future<void> setApkAutomatic(bool enabled) async {}

Future<void> checkApkUpdate({bool manual = true}) async {}

Future<void> skipApkUpdate(ApkRelease release) async {}

Future<void> installApkUpdate(ApkRelease offered) async {}

Future<void> installFoundApk() async {}

void stopApkUpdate() {}

Map<String, Object?> apkUpdatesContext() => const {};

Map<String, Object?> apkUpdatesState() => const {};
