// The few calls Dart makes into Android itself, over JNI.
import 'dart:async';

import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';

import 'android_app.g.dart' as android;
import 'notifications.g.dart' as notifications;

/// The ID Android gives this app alone on this device, which a reinstall
/// doesn't change (analytics.dart).
String? androidId() {
  final context = androidApplicationContext;
  final resolver = JClass.forName('android/content/Context')
    .instanceMethodId('getContentResolver', '()Landroid/content/ContentResolver;')
    .call(context, JObject.type, const []);
  final settings = JClass.forName(r'android/provider/Settings$Secure');
  final name = 'android_id'.toJString();
  final id = settings
    .staticMethodId('getString', '(Landroid/content/ContentResolver;Ljava/lang/String;)Ljava/lang/String;')
    .callNullable(settings, JString.type, [resolver, name]);
  return id?.toDartString(releaseOriginal: true);
}

({String? release, int sdk})? _androidBuildVersion() {
  JClass? version;
  try {
    version = JClass.forName(r'android/os/Build$VERSION');
    final release = version
      .staticFieldId('RELEASE', 'Ljava/lang/String;')
      .getNullable(version, JString.type)
      ?.toDartString(releaseOriginal: true);
    final sdk = version.staticFieldId('SDK_INT', 'I').get(version, jint.type);
    return (release: release, sdk: sdk);
  } on Object {
    return null;
  } finally {
    version?.release();
  }
}

/// Android's API level, 0 if it can't be read.
int androidSdk() => _androidBuildVersion()?.sdk ?? 0;

/// Android's release and API level, such as `Android 9 (API 28)`, for kaput
/// (diagnostics.dart): Dart's `Platform.operatingSystemVersion` is the vendor's
/// build ID (`PPR1.180610.011…`), not the Android release.
String? androidSystem() {
  final build = _androidBuildVersion();
  if (build == null) return null;
  final release = build.release;
  return release == null || release.isEmpty ? 'Android (API ${build.sdk})' : 'Android $release (API ${build.sdk})';
}

/// Coarse Android release version (`9`, `14`, `8.1`) for analytics
/// (analytics.dart), never a vendor build fingerprint.
String? androidVersion() {
  final build = _androidBuildVersion();
  if (build == null) return null;
  if (build.release case final release?) {
    final match = _androidReleaseNumber.firstMatch(release.trim());
    if (match != null) {
      final major = match.group(1)!;
      final minor = match.group(2);
      return minor == null || minor == '0' ? major : '$major.$minor';
    }
  }
  return _androidVersionsBySdk[build.sdk];
}

final _androidReleaseNumber = RegExp(r'^(\d{1,3})(?:\.(\d{1,2}))?');

const _androidVersionsBySdk = {
  21: '5',
  22: '5.1',
  23: '6',
  24: '7',
  25: '7.1',
  26: '8',
  27: '8.1',
  28: '9',
  29: '10',
  30: '11',
  31: '12',
  32: '12',
  33: '13',
  34: '14',
  35: '15',
  36: '16',
};

/// The cookies the app's web views would send to [url], as a `Cookie` header
/// (youtube_sign_in.dart): webview_flutter's own list cuts a value at its last
/// `=`.
String? androidCookies(String url) {
  final managers = JClass.forName('android/webkit/CookieManager');
  final manager = managers
    .staticMethodId('getInstance', '()Landroid/webkit/CookieManager;')
    .call(managers, JObject.type, const []);
  final name = url.toJString();
  final cookies = managers
    .instanceMethodId('getCookie', '(Ljava/lang/String;)Ljava/lang/String;')
    .callNullable(manager, JString.type, [name]);
  return cookies?.toDartString(releaseOriginal: true);
}

/// Tells the app's Android side the player is starting (player.dart).
void androidPlayerStarts() => android.App.playerStarts();

// Notifications.java, for notifications.dart.

notifications.Context get _context => androidApplicationContext.as(notifications.Context.type);

/// Whether Android shows the app's notifications of new episodes.
bool androidNotifies() => notifications.Notifications.allowed(_context);

/// Whether it does, once the listener has answered Android, which asks them
/// at most twice.
Future<bool> androidAskToNotify() async {
  final answer = Completer<void>();
  notifications.Notifications.ask(_context, notifications.Notifications$Listener.implement(
    notifications.$Notifications$Listener(answered: answer.complete, answered$async: true),
  ));
  await answer.future;
  return androidNotifies();
}

/// Posts a notification that opens [link], one of the app's own.
void androidNotify({required String title, required String body, required String link}) {
  final texts = [for (final text in [title, body, link]) text.toJString()];
  notifications.Notifications.show(_context, texts[0], texts[1], texts[2]);
  for (final text in texts) {
    text.release();
  }
}

/// Opens the app's notifications in Android's settings.
void androidNotificationSettings() => notifications.Notifications.openSettings(_context);
