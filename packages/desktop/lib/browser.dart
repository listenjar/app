// The browser the app runs in: none here (browser_web.dart is the web's).
import 'package:package_info_plus/package_info_plus.dart';

/// The browser's User-Agent, for analytics to read the system from.
String? get browserUserAgent => null;

/// What the browser is on, where it knows better than its User-Agent.
String? get browserDevice => null;

/// What this build is: its version and build number.
Future<PackageInfo> packageInfo() => PackageInfo.fromPlatform();
