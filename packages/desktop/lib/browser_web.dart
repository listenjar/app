// The browser the app runs in (browser.dart stands in elsewhere).
import 'dart:math';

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
