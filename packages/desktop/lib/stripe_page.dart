// Stripe's Checkout and billing portal, as an installed app opens them: in
// the browser, which Stripe sends back to the app's own scheme. In a browser
// the app is the page, and goes there itself (stripe_page_web.dart).
import 'package:url_launcher/url_launcher.dart';

import 'config.dart' show appScheme;

/// Where Stripe sends the browser back, whether the listener paid, left or
/// changed their plan: this app's own address, which brings it to the front,
/// and coming back asks for the plan (backend_sync.dart).
String? get stripeReturn => Uri(scheme: appScheme, host: 'plans').toString();

/// Opens [url], one of Stripe's pages, in the browser; whether it opened.
Future<bool?> openStripePage(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);

/// Nothing: an installed app never leaves for Stripe.
DateTime? takeStripeReturn() => null;
