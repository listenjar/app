// Stripe's Checkout and billing portal in a browser, where the app is the
// page: the page itself goes there, as it goes to Google
// (google_return_web.dart). A new tab opened once the API has answered isn't
// the listener's tap any more, and browsers block it (Safari, every browser
// on an iPhone, any browser after the sign-in on the way to a plan). Stripe
// sends the page back to the app's address, which the API knows; that it left
// for Stripe waits in sessionStorage, which only this tab reads, so the page
// that loads again asks for the plan (backend_sync.dart).
import 'package:web/web.dart' as web;

const _kept = 'listenjar-stripe';

/// How long ago the page may have left for Stripe and still be coming back
/// from it.
const _recent = Duration(hours: 1);

/// None: the API sends Stripe back to the app in a browser by itself.
String? get stripeReturn => null;

/// Sends the page to [url], one of Stripe's. Null: the page is leaving, and
/// there is nothing to say of it.
Future<bool?> openStripePage(Uri url) async {
  web.window.sessionStorage.setItem(_kept, '${DateTime.now().millisecondsSinceEpoch}');
  web.window.location.assign('$url');
  return null;
}

/// When this tab left for Stripe, once, if it did lately: the page is back
/// from there, by Stripe's return or the Back button.
DateTime? takeStripeReturn() {
  final kept = web.window.sessionStorage.getItem(_kept);
  if (kept == null) return null;
  web.window.sessionStorage.removeItem(_kept);
  final at = int.tryParse(kept);
  if (at == null) return null;
  final left = DateTime.fromMillisecondsSinceEpoch(at);
  return DateTime.now().difference(left) < _recent ? left : null;
}
