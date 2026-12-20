// The browser the app runs in: none here (browser_web.dart is the web's).
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

/// The browser's User-Agent, for analytics to read the system from.
String? get browserUserAgent => null;

/// What the browser is on, where it knows better than its User-Agent.
String? get browserDevice => null;

/// Coarse OS version and browser name from Chromium Client Hints, when running
/// in a browser that exposes them.
Future<({String? osVersion, String? browser})> browserClientHints() async => (osVersion: null, browser: null);

/// A browser cuts a stack at its first ten frames unless told (browser_web.dart).
void keepDeepStacks() {}

/// Calls [flush] when a browser tab hides or unloads; no-op outside web.
void onPageLeave(void Function() flush) {}

/// Whether a browser's tab is out of sight; never outside one.
bool get pageHidden => false;

/// Calls [shown] each time a browser's tab comes into sight; no-op outside web.
void onPageShown(void Function() shown) {}

/// Posts [text] to [address] with a browser's cookies for it; outside a browser
/// there are none, and nothing goes.
Future<bool> postWithCookies(Uri address, String text) async => false;

/// HTTP client for kaput diagnostics reports.
http.Client diagnosticsClient() => http.Client();

/// What this build is: its version and build number. An iPhone's and iPad's
/// says X.Y.0 of itself for every release of X.Y, as TestFlight reviews a
/// version's first build in full and waves the rest through, so its build is
/// told which release it is (tool/build.ts).
Future<PackageInfo> packageInfo() async {
  final info = await PackageInfo.fromPlatform();
  const release = String.fromEnvironment('LISTENJAR_VERSION');
  if (release.isEmpty) return info;
  return PackageInfo(
    appName: info.appName,
    packageName: info.packageName,
    version: release,
    buildNumber: info.buildNumber,
    buildSignature: info.buildSignature,
    installerStore: info.installerStore,
  );
}
