// The runners' side of shared links (shared_links.dart): Android's wait in
// SharedLinks.java, which Dart calls over JNI; iOS's in SharedLinks.swift,
// over FFI. SharedLinks.java also says whether Android sends YouTube links
// here, for Settings' YouTube links (settings_page.dart).
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart' show androidApplicationContext;
import 'package:objective_c/objective_c.dart' as objc;

import 'runner_ios.g.dart' as ios;
import 'shared_links.g.dart' as android;

// SharedLinks.java pings from the activity, on the main thread, which is
// also the UI thread: the ping comes here as a message (async), after the
// activity's callback returns. take() is quick enough for that thread.
void listenAndroidLinks(void Function(String link) take) {
  void arrived() {
    final links = android.SharedLinks.take()!;
    for (final link in links.asDart()) {
      take(link!.toDartString(releaseOriginal: true));
    }
    links.release();
  }

  android.SharedLinks.listen(android.SharedLinks$Listener.implement(
    android.$SharedLinks$Listener(arrived: arrived, arrived$async: true),
  ));
}

// SharedLinks.swift pings on the main thread, which is the UI thread; the
// ping comes here as a message, after the scene callback returns.
void listenIOSLinks(void Function(String link) take) {
  ios.LJSharedLinks.listen(ios.ObjCBlock_ffiVoid.listener(() {
    for (final link in ios.LJSharedLinks.take().asDart()) {
      take(objc.NSString.as(link).toDartString());
    }
  }, keepIsolateAlive: false));
}

final android.Context _context = androidApplicationContext.as(android.Context.type);

/// Whether a YouTube link tapped in another app opens here, on Android.
bool androidOpensYouTube() => android.SharedLinks.opensYouTube(_context);

/// Whether the YouTube app still opens YouTube's links, on Android.
bool androidYouTubeHasLinks() => android.SharedLinks.youTubeHasLinks(_context);

/// Opens Android's screen for the links the YouTube app opens, or this app,
/// with a toast over it saying [hint].
void openAndroidLinkSettings({required bool youTube, String? hint}) {
  final text = hint?.toJString();
  android.SharedLinks.openLinkSettings(_context, youTube, text);
  text?.release();
}

/// Only a page's address carries a link (shared_links_web.dart).
void takePageLink(void Function(String link) take) {}
