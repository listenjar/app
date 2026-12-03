// The browser the app runs in (browser.dart stands in elsewhere).
import 'package:web/web.dart' as web;

/// The browser's User-Agent, for analytics to read the system from.
String? get browserUserAgent => web.window.navigator.userAgent;
