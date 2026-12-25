// No Android in a browser (android_calls.dart).
String? androidId() => null;

int androidSdk() => 0;

String? androidSystem() => null;

String? androidVersion() => null;

void androidPlayerStarts() {}

String? androidCookies(String url) => null;

bool androidNotifies() => false;

Future<bool> androidAskToNotify() async => false;

void androidNotify({required String title, required String body, required String link}) {}

void androidNotificationSettings() {}
