// The few calls Dart makes into Android itself, over JNI.
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';

import 'android_app.g.dart' as android;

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

/// Tells the app's Android side the player is starting (player.dart).
void androidPlayerStarts() => android.App.playerStarts();
