// The plans left for Google's or Apple's page, in a browser, where the app is
// the page and starts afresh once it's back (google_return_web.dart,
// apple_return_web.dart). The plan the listener picked waits in
// sessionStorage, which only this tab reads, while the sheet asks them to sign
// in, so the free week they pressed for starts, or Checkout opens, once
// they're in.
import 'dart:convert';

import 'package:web/web.dart' as web;

/// What the plans were on as the page left to sign in: the picked [price], by
/// its lookup key, and how they opened.
typedef PlansReturn = ({String price, String title, bool cloud, String from});

const _kept = 'listenjar-plans';

/// Keeps [left] in case the page leaves now; null once it won't.
void leavePlans(PlansReturn? left) => left == null
  ? web.window.sessionStorage.removeItem(_kept)
  : web.window.sessionStorage.setItem(
      _kept,
      jsonEncode({'price': left.price, 'title': left.title, 'cloud': left.cloud, 'from': left.from}),
    );

/// What the page left the plans on, once.
PlansReturn? takePlansReturn() {
  final kept = web.window.sessionStorage.getItem(_kept);
  if (kept == null) return null;
  web.window.sessionStorage.removeItem(_kept);
  return switch (jsonDecode(kept)) {
    {'price': final String price, 'title': final String title, 'cloud': final bool cloud, 'from': final String from} =>
      (price: price, title: title, cloud: cloud, from: from),
    _ => null,
  };
}
