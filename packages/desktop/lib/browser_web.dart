// The browser the app runs in (browser.dart stands in elsewhere).
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:web/web.dart' as web;

/// The browser's User-Agent, for analytics to read the system from.
String? get browserUserAgent => web.window.navigator.userAgent;

/// A screen this narrow on a touch device is a phone's, as Android has it.
const _phoneWidth = 600;

/// What the browser is on, as duckfunnel names it, where it knows better than
/// its User-Agent: Safari on an iPad says it's a Mac, and Chrome on a big
/// Android tablet that it's Linux (listenjar.com does the same,
/// apps/web/src/lib/visits.ts). A computer, a TV or a console has no touch
/// screen to go by, and its User-Agent says.
String? get browserDevice {
  final agent = web.window.navigator.userAgent;
  final touch = web.window.navigator.maxTouchPoints > 1;
  final screen = web.window.screen;
  String held() => min(screen.width, screen.height) < _phoneWidth ? 'phone' : 'tablet';
  if (agent.contains('iPhone') || agent.contains('iPod')) return 'phone';
  // A Mac has no touch screen.
  if (agent.contains('iPad') || agent.contains('Macintosh') && touch) return 'tablet';
  // A computer with a touch screen is mostly pointed at with a mouse or a pad.
  if (touch && (agent.contains('Android') || web.window.matchMedia('(pointer: coarse)').matches)) return held();
  return null;
}

/// Coarse OS version and browser name from Chromium Client Hints when the
/// declared platform agrees with [web.window.navigator.userAgent].
Future<({String? osVersion, String? browser})> browserClientHints() async {
  try {
    final nav = web.window.navigator as JSObject;
    final rawData = nav['userAgentData'];
    if (rawData == null || !rawData.typeofEquals('object')) return (osVersion: null, browser: null);
    final data = rawData as JSObject;
    final browser = _hintBrowser(data);
    final rawPlatform = data['platform'];
    final platform = rawPlatform != null && rawPlatform.typeofEquals('string') ? (rawPlatform as JSString).toDart : '';
    final agent = web.window.navigator.userAgent;
    if (!_platformMatchesAgent(platform, agent)) return (osVersion: null, browser: browser);
    final fn = data['getHighEntropyValues'];
    if (fn == null || !fn.typeofEquals('function')) return (osVersion: null, browser: browser);
    final raw = await data.callMethod<JSPromise<JSObject>>('getHighEntropyValues'.toJS, ['platformVersion'.toJS].toJS).toDart;
    final pv = raw['platformVersion'];
    final platformVersion = pv != null && pv.typeofEquals('string') ? (pv as JSString).toDart : '';
    return (osVersion: _coarseHintVersion(platform, platformVersion), browser: browser);
  } on Object {
    return (osVersion: null, browser: null);
  }
}

String? _hintBrowser(JSObject data) {
  final brands = data['brands'];
  if (brands == null || !brands.typeofEquals('object')) return null;
  final obj = brands as JSObject;
  final length = switch (obj['length']) {
    final JSNumber n => n.toDartDouble.toInt(),
    _ => 0,
  };
  for (var i = 0; i < length; i++) {
    final item = obj.getProperty(i.toJS);
    if (item == null || !item.typeofEquals('object')) continue;
    final brand = (item as JSObject)['brand'];
    if (brand != null && brand.typeofEquals('string') && (brand as JSString).toDart == 'Brave') return 'brave';
  }
  return null;
}

bool _platformMatchesAgent(String platform, String agent) => switch (platform) {
  'Windows' => agent.contains('Windows'),
  'macOS' => agent.contains('Macintosh') || agent.contains('Mac OS X'),
  'Android' => agent.contains('Android'),
  'Chrome OS' => agent.contains('CrOS'),
  _ => false,
};

String? _coarseHintVersion(String platform, String raw) {
  final match = RegExp(r'^(\d+)(?:\.(\d+))?').firstMatch(raw.trim());
  if (match == null) return null;
  final majorText = match.group(1)!;
  final major = int.tryParse(majorText) ?? 0;
  if (platform == 'Windows') {
    if (major >= 13) return '11';
    if (major >= 1) return '10';
    return null;
  }
  if (platform == 'Chrome OS') return major > 0 ? majorText : null;
  final minor = match.group(2);
  return minor == null || minor == '0' ? majorText : '$majorText.$minor';
}

/// What this build is, from the version.json at the page's base (index.html's
/// `<base href>`, the site’s root, where tool/web.ts keeps it). Told so, as
/// package_info_plus 10.2.2 otherwise looks first in Flutter's asset folder,
/// and a deployed build names that by a path alone (`/b/<hash>/`), whose origin
/// it can’t read: it throws, and never gets to the page's base.
/// A browser keeps a stack's first ten frames, which Dart's own futures,
/// streams and logging fill before the app's code: keep enough to reach it
/// (diagnostics.dart reads them).
void keepDeepStacks() {
  if (globalContext['Error'] case final JSObject error) error['stackTraceLimit'] = 64.toJS;
}

/// Calls [flush] when the page hides or unloads so queued kaput reports still go
/// out if the listener refreshes or closes the tab right after a playback stall.
void onPageLeave(void Function() flush) {
  web.window.addEventListener('pagehide', ((web.Event _) => flush()).toJS);
  web.document.addEventListener('visibilitychange', ((web.Event _) {
    if (web.document.visibilityState == 'hidden') flush();
  }).toJS);
}

/// Whether the tab is out of sight. Flutter says a tab opened behind others is
/// resumed until it's first been hidden.
bool get pageHidden => web.document.visibilityState == 'hidden';

/// Calls [shown] each time the tab comes into sight, as Flutter doesn't for
/// one opened behind others.
void onPageShown(void Function() shown) {
  web.document.addEventListener('visibilitychange', ((web.Event _) {
    if (web.document.visibilityState == 'visible') shown();
  }).toJS);
}

/// Sends kaput reports with `keepalive: true` (when within the 64 KiB browser
/// limit) so a flush on tab close or reload survives navigation.
http.Client diagnosticsClient() => _KeepaliveClient();

final class _KeepaliveClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bytes = await request.finalize().toBytes();
    final headers = web.Headers();
    request.headers.forEach((name, value) => headers.set(name, value));
    final init = web.RequestInit(
      method: request.method,
      headers: headers,
      body: bytes.isEmpty ? null : bytes.toJS,
      keepalive: bytes.length <= 60 * 1024,
      credentials: 'omit',
      referrerPolicy: 'no-referrer',
    );
    final response = await web.window.fetch('${request.url}'.toJS, init).toDart;
    return http.StreamedResponse(const Stream.empty(), response.status, request: request);
  }
}

/// Posts [text] to [address] with the browser's cookies for it: listenjar.com's,
/// which is one site with the app's to the browser, so they go. True when it
/// answered with a 2xx, which it does only to the app's own origin.
Future<bool> postWithCookies(Uri address, String text) async {
  final init = web.RequestInit(method: 'POST', body: text.toJS, credentials: 'include', referrerPolicy: 'no-referrer');
  return (await web.window.fetch('$address'.toJS, init).toDart).ok;
}

Future<PackageInfo> packageInfo() => PackageInfo.fromPlatform(baseUrl: web.document.baseURI);
