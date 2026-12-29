// What has to be in place before anything else runs. Most of the installed apps
// need nothing; iOS goes to YouTube its own way (ipv6_first.dart), and a browser
// gets its files, HTTP and SQLite here (platform_start_web.dart).
import 'dart:io';

import 'ipv6_first.dart';

Future<void> preparePlatform() async {
  if (Platform.isIOS) HttpOverrides.global = IPv6First();
}
