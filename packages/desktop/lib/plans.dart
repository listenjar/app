// Plans in the window: which plan the listener is on and how much of its
// storage they use, the sheet that sends them to Stripe Checkout, which the
// API makes for the signed-in listener (prices from lib/pricing, `moon run
// app:codegen`), or on the App Store build of the iPhone and iPad app sells
// them through in-app purchase (in_app_purchase.dart), the sheet that makes
// room when the storage is full, and naming a podcast of their own. The
// backend decides what a plan allows (public.yaml); this only shows it.
//
// Free is the whole podcast player, single YouTube videos included, on this
// device. Every plan adds YouTube: following playlists and channels, and
// podcasts of the listener's own, with the library on every device. RSS
// 10 GB and RSS 100 GB add Listenjar RSS: a show the listener gets an RSS
// feed for keeps its audio (in code, it is in their Cloud), for any podcast
// app, and their own podcasts come to every device too. Local YouTube has a
// free week first, one tap here with no card, once per account (the API's
// startTrial), which free_week.dart then confirms; on the App Store build,
// Apple's introductory offer is the free week instead, since only in-app
// purchase may unlock a plan there. A listener who pays already, or was
// granted a plan, is told which one the sheet opens on; a smaller plan is in
// theirs (Local YouTube in an RSS plan), so it's never offered, and a bigger
// one still is.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'analytics.dart';
import 'backend/api.dart';
import 'cloud.dart' show failure;
import 'config.dart';
import 'feeds.dart';
import 'free_week.dart';
import 'in_app_purchase.dart';
import 'links.dart';
import 'marks.dart';
import 'plans_return.dart' if (dart.library.js_interop) 'plans_return_web.dart';
import 'pricing/catalog.dart' as pricing;
import 'sign_in_form.dart';
import 'stripe_page.dart' if (dart.library.js_interop) 'stripe_page_web.dart';
import 'support.dart';
import 'theme.dart' as brand;
import 'ui.dart' show Artwork, Services, spokenDay;

/// Where the plans sheet's sign-in is.
enum _SignInStep { ways, email, forgot }

/// What every plan adds to Free, as the pricing page puts it.
const _planPerks = [
  'YouTube channels and playlists, in sync',
  'Custom podcasts from any videos',
  'Library synced across all devices',
];

/// Whether the listener's plan unlocks the paid features on this device:
/// any plan, Local YouTube included.
bool isPaid(User? user) => user?.plan == Plan.paid;

/// Whether the listener's plan has Listenjar RSS: RSS 10 GB or 100 GB.
/// Local YouTube pays without it.
bool hasCloud(User? user) => user?.plan == Plan.paid && user?.storageLimitBytes != null;

/// The catalog plan the listener pays for, by its storage.
pricing.Plan? catalogPlan(User user) => switch (user.plan) {
  Plan.free => null,
  Plan.paid => pricing.plans.where((p) => p.storageBytes == (user.storageLimitBytes ?? 0)).firstOrNull,
};

/// A bigger RSS plan than the listener's, if there is one.
pricing.Plan? biggerPlan(User user) => pricing.plans.where((p) => p.cloud && p.storageBytes > (user.storageLimitBytes ?? 0)).firstOrNull;

/// The plan's name: "RSS 10 GB", "Local YouTube" (an older catalog's
/// "Listenjar " prefix dropped).
String _size(pricing.Plan plan) => plan.name.replaceFirst(RegExp(r'^Listenjar\s+'), '');

/// "RSS 10 GB plan", or "Free plan".
String planName(User user) => switch (user.plan) {
  Plan.free => 'Free plan',
  Plan.paid when trialEnds(user) != null => 'Local YouTube free week',
  Plan.paid => switch (catalogPlan(user)) {
    final plan? => '${_size(plan)} plan',
    null => 'Your plan',
  },
};

/// Storage in decimal units, as plans are sold: "820 MB", "3.2 GB", "10 GB".
String formatBytes(int bytes) {
  const mb = 1000 * 1000, gb = 1000 * mb;
  if (bytes == 0) return '0 MB';
  if (bytes < mb) return '<1 MB';
  if (bytes < gb) return '${(bytes / mb).round()} MB';
  final value = bytes / gb;
  return value < 10 && value.roundToDouble() != value ? '${value.toStringAsFixed(1)} GB' : '${value.round()} GB';
}

String _money(int cents, String currency) {
  final symbol = currency == 'usd' ? r'$' : '${currency.toUpperCase()} ';
  return cents % 100 == 0 ? '$symbol${cents ~/ 100}' : '$symbol${(cents / 100).toStringAsFixed(2)}';
}

/// "about 170 hours", from the plan's description.
String? _hours(pricing.Plan plan) => RegExp(r'\((about [^)]+)\)').firstMatch(plan.description)?.group(1);

/// How long Local YouTube's free week lasts (apps/web/src/lib/trial.ts in
/// the listenjar monorepo).
const trialDays = 7;

/// Whether someone new may start it here with a tap: anywhere but on the App
/// Store build, where Apple offers it instead.
bool get hasFreeWeek => InAppPurchases.instance == null;

/// When the listener's free week of Local YouTube ends, while it's their
/// plan: the week alone, which Checkout may replace.
DateTime? trialEnds(User? user) => switch (DateTime.tryParse(user?.trial?.endsAt ?? '')) {
  final ends? when ends.isAfter(DateTime.now()) => ends,
  _ => null,
};

/// Whether the free week ends today, by this device's calendar.
bool _endsToday(DateTime ends) => spokenDay(ends) == spokenDay(DateTime.now());

/// "Your free week is on until Monday, Jan 4. There’s nothing to pay now.",
/// while it is.
String trialOn(DateTime ends) =>
  'Your free week ${_endsToday(ends) ? 'ends today' : 'is on until ${spokenDay(ends)}'}. There’s nothing to pay now.';

/// "$29.99 a year": what Local YouTube costs after its free week.
String get localYearly => _yearly(pricing.plans.firstWhere((p) => !p.cloud));

/// "$29.99 a year", Local YouTube's price.
String _yearly(pricing.Plan plan) {
  final year = plan.price(pricing.PlanInterval.yearly)!;
  return '${_money(year.amount, year.currency)} a year';
}

/// The smallest plan with Listenjar RSS: what Local YouTube is offered.
pricing.Plan get smallestRssPlan => pricing.plans.firstWhere((p) => p.cloud);

/// "RSS 10 GB".
String planTitle(pricing.Plan plan) => _size(plan);

/// "$5.99 a month or $59 a year · about 170 hours of audio".
String planOffer(pricing.Plan plan) => [
  [
    for (final price in plan.prices)
      '${_money(price.amount, price.currency)} a ${price.interval == pricing.PlanInterval.monthly ? 'month' : 'year'}',
  ].join(' or '),
  if (_hours(plan) case final hours?) '$hours of audio',
].join(' · ');

/// Stripe Checkout for [price], made by the API for the signed-in listener.
Future<Uri> _checkoutUrl(Account account, pricing.PlanPrice price) async {
  final checkout = await account.api
    .createCheckout(body: CheckoutRequest(price: price.lookupKey, returnUrl: stripeReturn))
    .asCancellable(account.timeout());
  return Uri.parse(checkout.url);
}

/// Stripe's billing portal, where the signed-in listener changes or cancels
/// their plan.
Future<Uri> _portalUrl(Account account) async {
  final portal = await account.api
    .createBillingPortal(body: BillingPortalRequest(returnUrl: stripeReturn))
    .asCancellable(account.timeout());
  return Uri.parse(portal.url);
}

/// Opens [url], one of Stripe's pages: in the browser, or in a browser as
/// the page itself, which then says nothing (stripe_page_web.dart).
Future<void> _openStripe(Account account, ScaffoldMessengerState? messenger, Uri url) async {
  account.stripeOpenedAt = DateTime.now();
  final opened = await openStripePage(url);
  if (opened == null) return;
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(opened
        ? 'Finish in your browser. Your plan shows here once it’s done.'
        : 'Couldn’t open your browser. Try again.'),
    ));
}

/// Where an App Store plan is cancelled, on iPhone and iPad.
const appleSubscriptions = 'Settings → Apple Account → Subscriptions';

/// Opens the billing portal in the browser, to change or cancel the plan; a
/// plan Apple bills changes in Apple's own sheet on the App Store build, and
/// on an iPhone or iPad elsewhere. On the App Store build outside the US, a
/// plan bought on listenjar.com changes where it was bought.
Future<void> manageBilling(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final account = Services.of(context).account;
  void tell(String message) => messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
  final store = InAppPurchases.instance;
  if (account.user?.appStoreBilling ?? false) {
    if (store == null || !await store.manage()) tell('Apple bills your plan. Change or cancel it in $appleSubscriptions.');
    return;
  }
  if (store != null && !store.unitedStates) {
    tell(_billedElsewhere);
    return;
  }
  try {
    await _openStripe(account, messenger, await _portalUrl(account));
  } catch (e) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(failure('Couldn’t open your plan', e, other: 'Try again.'))));
  }
}

/// A quiet button on paper or mist: white, deep paper under the pointer.
ButtonStyle whiteButton(brand.Palette p) => p.button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
  backgroundColor: WidgetStateProperty.fromMap({
    WidgetState.hovered: p.held,
    WidgetState.any: p.panel,
  }),
);

/// A thin pill of how full the storage is: accent, danger once full.
final class StorageMeter extends StatelessWidget {
  const StorageMeter({super.key, required this.used, required this.limit, this.width = 140});
  final int used;
  final int limit;
  final double width;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final fraction = limit <= 0 ? 0.0 : (used / limit).clamp(0.0, 1.0);
    return Semantics(
      label: 'Storage',
      value: '${(fraction * 100).round()}%',
      child: Container(
        width: width,
        height: 6,
        decoration: BoxDecoration(color: p.track, borderRadius: BorderRadius.circular(3)),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          // A sliver shows even a little use.
          widthFactor: used > 0 ? fraction.clamp(0.03, 1.0) : 0,
          child: Container(
            decoration: BoxDecoration(
              color: fraction >= 1 ? p.danger : p.link,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
        ),
      ),
    );
  }
}

/// A notice in the feeds' column: what happened in a line, what it means
/// underneath, and what to do about it. [tone] danger for something that
/// stopped, mist for an offer.
final class Notice extends StatelessWidget {
  const Notice({super.key, required this.title, required this.body, required this.actions, this.danger = false});
  final String title;
  final String body;
  final List<Widget> actions;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: danger ? p.panel : p.tint,
        borderRadius: BorderRadius.circular(brand.radiusTile),
        boxShadow: danger && !p.onInk ? const [brand.shadowSoft] : null,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 18, 18),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: text.titleMedium!.copyWith(fontSize: 15, color: danger ? p.danger : p.fg)),
              const SizedBox(height: 4),
              Text(body, style: text.bodySmall!.copyWith(color: p.fgSoft)),
            ]),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 20),
            Wrap(spacing: 8, runSpacing: 8, children: actions),
          ],
        ]),
      ),
    );
  }
}

/// Whether the window is phone-narrow: sheets hug its edges closer.
bool _narrow(BuildContext context) => MediaQuery.sizeOf(context).width < 480;

Widget _sheet({required BuildContext context, required Widget child, double width = 520}) {
  final p = brand.Surface.of(context);
  final narrow = _narrow(context);
  return Dialog(
    backgroundColor: p.sheet,
    surfaceTintColor: p.sheet,
    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
    insetPadding: EdgeInsets.all(narrow ? 16 : 24),
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: Padding(
        padding: narrow ? const EdgeInsets.fromLTRB(20, 20, 20, 20) : const EdgeInsets.fromLTRB(28, 26, 28, 24),
        child: child,
      ),
    ),
  );
}

/// The plans' own sheet: the ink panel with its two glows, as the pricing
/// page shows them.
Widget _inkSheet({required BuildContext context, required Widget child, double width = 520}) {
  final narrow = _narrow(context);
  return Dialog(
    backgroundColor: brand.ink,
    surfaceTintColor: brand.ink,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(brand.radiusSheet),
      side: const BorderSide(color: brand.inkLine),
    ),
    insetPadding: EdgeInsets.all(narrow ? 12 : 24),
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: width),
      child: brand.inkSurface(
        child: Padding(
          padding: narrow ? const EdgeInsets.fromLTRB(20, 22, 20, 4) : const EdgeInsets.fromLTRB(32, 30, 32, 10),
          child: child,
        ),
      ),
    ),
  );
}

/// Closes the plans sheet: an ink-tile circle.
Widget _closeOnInk(BuildContext context) => IconButton(
  tooltip: 'Close',
  style: IconButton.styleFrom(
    backgroundColor: brand.inkTile,
    hoverColor: const Color(0x14FFFFFF),
    highlightColor: const Color(0x1AFFFFFF),
    minimumSize: const Size.square(36),
    padding: EdgeInsets.zero,
  ),
  onPressed: () => Navigator.pop(context),
  icon: const GlyphIcon(Glyphs.close, size: 18, color: brand.snowSoft),
);

/// A plan bought on listenjar.com, seen in the App Store build outside the
/// US, where the app may not send anyone to pay elsewhere.
const _billedElsewhere = 'You bought your plan outside the App Store, so it changes there.';

/// An App Store purchase made for another Listenjar account.
const _otherAccount = 'This Apple Account’s plan belongs to another Listenjar account. Sign in to that one to use it.';

/// A quiet button on the ink, at least 44 points tall.
final _quietOnInk = brand.Palette.ink.button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
  minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
);

/// A small link on the ink, as tall as a finger needs.
final _linkOnInk = TextButton.styleFrom(
  foregroundColor: brand.snowSoft,
  minimumSize: const Size(44, 44),
  padding: const EdgeInsets.symmetric(horizontal: 8),
  textStyle: const TextStyle(fontSize: 13, decoration: TextDecoration.underline, decorationColor: Color(0x59F3F4F7)),
);

/// One of listenjar.com's pages, in the browser.
Future<void> _openWeb(String path) =>
  launchUrl(currentConfig().web.resolve(path), mode: LaunchMode.externalApplication);

/// Where the plans open from, as it's [counted] (analytics.dart): what the
/// listener was after, never which show or video.
enum PlansFrom {
  /// listenjar.com's pricing page, or a guide of its.
  pricingPage('pricing_page'),
  settings('settings'),

  /// Following a YouTube playlist or channel.
  follow('follow'),

  /// A followed one whose new videos stopped with the plan.
  newVideos('new_videos'),
  ownPodcast('own_podcast'),
  queue('queue'),
  download('download'),

  /// An episode that plays alone on Free.
  playOne('play_one'),
  rssFeed('rss_feed'),
  share('share'),
  storageFull('storage_full'),

  /// Whoever debugs the app (main.dart's control).
  control('control');

  const PlansFrom(this.counted);
  final String counted;
}

/// The plans' title when nothing in particular opened them.
const _plansTitle = 'Whole channels, with a plan';

/// The sheet of plans: pick one and how often to pay, then pay on Stripe
/// Checkout in the browser, signing in here first if need be. [title] says
/// why it opened; [cloud] when it's for something only Listenjar RSS does,
/// which leaves Local YouTube out; [price], a price's lookup key, opens it on
/// that plan and billing period, one it doesn't sell on the usual ones.
/// Someone who pays already (on Local YouTube) changes plans in the billing
/// portal instead.
///
/// A free week started here is confirmed (free_week.dart) with [next] as its
/// button, what the listener was doing: "Follow “Lex Fridman”". Whether they
/// pressed it, to go on with that.
Future<bool> showPlans(
  BuildContext context, {
  required PlansFrom from,
  String title = _plansTitle,
  bool cloud = false,
  String? price,
  String? next,
}) => _showPlans(context, from: from.counted, title: title, cloud: cloud, price: price, next: next);

/// The plans again as the listener left them in a browser, whose page went to
/// Google or Apple to sign in and is back: at that step, which goes on to the
/// plan they picked.
Future<void> showPlansAgain(BuildContext context, PlansReturn left) =>
  _showPlans(context, from: left.from, title: left.title, cloud: left.cloud, price: left.price, again: true);

Future<bool> _showPlans(
  BuildContext context, {
  required String from,
  required String title,
  required bool cloud,
  String? price,
  String? next,
  bool again = false,
}) async {
  final s = Services.of(context);
  // The window's: the page that asked may be gone once the week starts.
  final window = Navigator.of(context, rootNavigator: true).context;
  final started = await showDialog<User>(
    context: context,
    builder: (_) => _PlansSheet(title: title, cloud: cloud, price: price, from: from, again: again, account: s.account, analytics: s.analytics),
  );
  final ends = DateTime.tryParse(started?.trial?.endsAt ?? '');
  if (ends == null || !window.mounted) return false;
  return showFreeWeek(window, ends, next: next);
}

/// What Listenjar RSS adds to every plan's perks, as the pricing page puts it.
const _cloudPerks = [
  'Audio-only RSS feeds for podcast apps',
  'Podcasts of your own on every device',
  'Storage counts YouTube audio only, never classic podcasts',
];

final class _PlansSheet extends StatefulWidget {
  const _PlansSheet({
    required this.title,
    required this.cloud,
    required this.price,
    required this.from,
    required this.again,
    required this.account,
    required this.analytics,
  });
  final String title;
  final bool cloud;

  /// The price asked for by a link, by its lookup key.
  final String? price;

  /// Where it opened from, as it's counted.
  final String from;

  /// Back in a browser from signing in with Google or Apple.
  final bool again;
  final Account account;
  final Analytics analytics;

  @override
  State<_PlansSheet> createState() => _PlansSheetState();
}

final class _PlansSheetState extends State<_PlansSheet> {
  late final _plans = [for (final p in pricing.plans) if (p.cloud || !widget.cloud) p];

  /// The plan and price asked for, when the sheet sells it.
  late final (pricing.Plan, pricing.PlanPrice)? _asked = [
    for (final plan in _plans)
      for (final price in plan.prices)
        if (price.lookupKey == widget.price) (plan, price),
  ].firstOrNull;
  late var _interval = _asked?.$2.interval ?? pricing.PlanInterval.monthly;
  late var _plan = _standOn(_asked?.$1);

  /// Signing in first, to go on to checkout once that's done, or to Restore
  /// Purchases when [_restoreNext].
  late var _signingIn = widget.again;
  var _signInStep = _SignInStep.ways;
  // Never disposed: it holds nothing to let go of.
  late final _signInFlow = SignInFlow(_account);
  var _restoreNext = false;

  /// Waiting on the API for Stripe's page, or on the App Store.
  var _opening = false;

  /// Waiting on Restore Purchases.
  var _restoring = false;

  /// Why the last try didn't open Stripe's page, or buy the plan.
  String? _problem;

  /// The guarantee's address writes to support.
  late final _writeToSupport = TapGestureRecognizer()..onTap = () => unawaited(contactSupport(context));

  /// Apple's refunds page, for a plan bought through the App Store.
  late final _reportProblem = TapGestureRecognizer()
    ..onTap = () => unawaited(launchUrl(Uri.parse('https://reportaproblem.apple.com'), mode: LaunchMode.externalApplication));

  /// The App Store, on its build of the iPhone and iPad app: plans are
  /// bought there.
  final InAppPurchases? _store = InAppPurchases.instance;

  Account get _account => widget.account;

  /// Paying for a plan: the free week alone isn't, and Checkout sells Local
  /// YouTube during it.
  bool get _paid => isPaid(_account.user) && trialEnds(_account.user) == null;

  /// The plan the listener pays for, or was granted, when the catalog has it.
  pricing.Plan? get _current => _paid ? catalogPlan(_account.user!) : null;

  /// Whether the listener's plan has all of [plan]'s, being bigger: Local
  /// YouTube in an RSS plan. Moving to it would be no upgrade.
  bool _included(pricing.Plan plan) => switch (_current) {
    final current? => plan.storageBytes < current.storageBytes,
    null => false,
  };

  /// What the sheet stands on: the plan [wanted], by a link or a tap, unless
  /// the listener's own has it all; else their own, or the smallest one bigger
  /// when it isn't listed (an RSS sheet, on Local YouTube); for anyone else,
  /// the first.
  pricing.Plan _standOn(pricing.Plan? wanted) => switch ((wanted, _current)) {
    (final wanted?, _) when !_included(wanted) => wanted,
    (_, final current?) when _plans.contains(current) => current,
    (_, _?) => _plans.firstWhere((p) => !_included(p), orElse: () => _plans.first),
    (_, null) => _plans.first,
  };

  /// Whether one tap starts the free week of [plan]: Local YouTube, off the
  /// App Store build, for an account that may still start it, or for someone
  /// signed out, who signs in first.
  bool _offersTrial(pricing.Plan plan) =>
    hasFreeWeek && !plan.cloud && switch (_account.user) {
      null => true,
      final user => user.trial?.available ?? false,
    };

  /// Tapped the free week signed out: once signed in to an account that had
  /// it, the sheet shows the price instead of opening Checkout.
  var _wantedTrial = false;

  /// Whether the App Store sells the plan here: on its build, to anyone but
  /// a listener who pays on listenjar.com already, whose plan changes there.
  bool get _inApp => _store != null && !(_paid && !(_account.user?.appStoreBilling ?? false));

  // Local YouTube is yearly only: picked on Monthly, it checks out yearly.
  pricing.PlanPrice get _price => _plan.price(_interval) ?? _plan.price(pricing.PlanInterval.yearly)!;

  @override
  void initState() {
    super.initState();
    _account.addListener(_accountChanged);
    _store?.addListener(_storeChanged);
    // Prices the App Store couldn't say before, it may say now.
    unawaited(_store?.loadPrices());
    if (widget.again) {
      _wantedTrial = _offersTrial(_plan);
      // Signed in already, by the time it's drawn.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _signingIn) _accountChanged();
      });
    } else {
      widget.analytics.plansOpened(from: widget.from, plan: _size(_plan), price: _price.lookupKey);
    }
  }

  @override
  void dispose() {
    leavePlans(null);
    _writeToSupport.dispose();
    _reportProblem.dispose();
    _account.removeListener(_accountChanged);
    _store?.removeListener(_storeChanged);
    super.dispose();
  }

  void _accountChanged() {
    if (_signingIn && _account.user != null) {
      _stay();
      if (_restoreNext) {
        unawaited(_restore());
      } else if (_current != null) {
        // Signed in to a plan already, from the pricing page say: the sheet
        // says which, with no week to start and nothing smaller to move to.
        _wantedTrial = false;
      } else {
        unawaited(_go());
      }
    }
    _plan = _standOn(_plan);
    setState(() {});
  }

  void _storeChanged() => setState(() {});

  /// Off the sign-in step, back at the plans or past it.
  void _stay() {
    _signingIn = false;
    leavePlans(null);
  }

  /// Signed out, the sign-in comes first; [restore] after it, else the plan.
  bool _signInFirst({bool restore = false}) {
    if (_account.user != null) return false;
    setState(() {
      _signingIn = true;
      _signInStep = _SignInStep.ways;
      _restoreNext = restore;
      _problem = null;
    });
    // In a browser, signing in with Google or Apple takes the page away.
    if (!restore) leavePlans((price: _price.lookupKey, title: widget.title, cloud: widget.cloud, from: widget.from));
    widget.analytics.planSignInShown(from: widget.from, plan: _size(_plan), price: _price.lookupKey);
    return true;
  }

  /// The plan through the App Store on its build; else Stripe Checkout for
  /// it, or the billing portal for someone who pays already, in the browser;
  /// their own plan, managed where it's billed.
  /// On the App Store build outside the US, a plan bought on listenjar.com
  /// changes where it was bought.
  Future<void> _go() async {
    if (_offersTrial(_plan)) _wantedTrial = true;
    if (_signInFirst()) return;
    // Their own plan: Manage plan, as Settings has it.
    if (_current != null && _plan == _current) {
      final managing = manageBilling(context);
      Navigator.pop(context);
      return managing;
    }
    if (_store case final store? when _inApp) return _buy(store);
    if (_offersTrial(_plan)) return _startTrial();
    if (_wantedTrial) {
      setState(() => _wantedTrial = false);
      return;
    }
    if (_store case final store? when !store.unitedStates) {
      setState(() => _problem = _billedElsewhere);
      return;
    }
    return _stripe();
  }

  /// Stripe Checkout for the plan, or the billing portal for someone who
  /// pays already, in the browser.
  Future<void> _stripe() async {
    if (_signInFirst()) return;
    setState(() {
      _opening = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final url = _paid
        ? await _portalUrl(_account)
        : await _checkoutUrl(_account, _price).catchError(
            // They pay already, as of a moment ago: the portal changes it.
            (_) => _portalUrl(_account),
            test: (e) => e is ApiStatusException && e.statusCode == 409,
          );
      if (!mounted) return;
      Navigator.pop(context);
      await _openStripe(_account, messenger, url);
    } catch (e) {
      if (mounted) {
        setState(() {
          _opening = false;
          _problem = failure('Couldn’t open checkout', e, other: 'Try again.');
        });
      }
    }
  }

  /// Starts the signed-in listener's free week of Local YouTube, here and
  /// now: no browser, no card. The sheet closes with who has it now.
  Future<void> _startTrial() async {
    setState(() {
      _opening = true;
      _wantedTrial = false;
      _problem = null;
    });
    try {
      final user = await _account.api.startTrial().asCancellable(_account.timeout());
      _account.take(user);
      if (mounted) Navigator.pop(context, user);
    } catch (e) {
      // Had it already, as of a moment ago: the sheet shows the price.
      if (e is ApiStatusException && e.statusCode == 409) unawaited(_account.refresh(force: true));
      if (mounted) {
        setState(() {
          _opening = false;
          _problem = e is ApiStatusException && e.statusCode == 409
            ? 'This account had its free week. Local YouTube is ${_yearly(_plan)}.'
            : failure('Couldn’t start your free week', e, other: 'Try again.');
        });
      }
    }
  }

  /// Buys the plan through the App Store, for the signed-in listener.
  Future<void> _buy(InAppPurchases store) async {
    setState(() {
      _opening = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    final plan = _size(_plan);
    final bought = await store.buy(_price);
    if (!mounted) return;
    if (bought case Bought.done || Bought.waiting) {
      Navigator.pop(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text(bought == Bought.done ? 'You’re on $plan.' : 'Waiting for approval. $plan starts once it’s approved.'),
        ));
      return;
    }
    setState(() {
      _opening = false;
      _problem = switch (bought) {
        Bought.otherAccount => _otherAccount,
        Bought.failed => 'Couldn’t buy $plan. Try again.',
        _ => null,
      };
    });
  }

  /// Restore Purchases: the plan the listener's Apple Account pays for comes
  /// back to their Listenjar account.
  Future<void> _restore() async {
    if (_signInFirst(restore: true)) return;
    final store = _store;
    if (store == null) return;
    setState(() {
      _restoring = true;
      _problem = null;
    });
    final messenger = ScaffoldMessenger.maybeOf(context);
    final restored = await store.restore();
    if (!mounted) return;
    if (restored == Restored.restored) {
      Navigator.pop(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(const SnackBar(content: Text('Your plan is back.')));
      return;
    }
    setState(() {
      _restoring = false;
      _problem = switch (restored) {
        Restored.nothing => 'This Apple Account has no Listenjar plan.',
        Restored.otherAccount => _otherAccount,
        _ => 'Couldn’t restore purchases. Try again.',
      };
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    if (_signingIn) return _signIn();
    final narrow = _narrow(context);
    final soft = text.bodySmall!.copyWith(color: brand.snowSoft);
    final store = _inApp ? _store : null;
    // The free week, during it and after it: Checkout sells Local YouTube.
    final weekEnds = trialEnds(_account.user);
    final weekOver = weekEnds == null && _account.user?.trial?.endsAt != null;
    final keep = !_plan.cloud && (weekEnds != null || weekOver);
    // How the listener stands comes before what's for sale: their plan, or
    // the free week, as the title itself when nothing in particular opened
    // the plans.
    final (title, standing) = switch ((_current, weekEnds)) {
      (final current?, _) => (widget.title, 'You’re on ${_size(current)}.'),
      (null, final ends?) when widget.title != _plansTitle => (widget.title, trialOn(ends)),
      (null, final ends?) when _endsToday(ends) => ('Your free week ends today', 'There’s nothing to pay now.'),
      (null, final ends?) => ('Your free week is on', 'Until ${spokenDay(ends)}. There’s nothing to pay now.'),
      (null, null) => (widget.title, null),
    };
    final note = Text(
      switch (store) {
        _? => 'Billed to your Apple Account. Renews until you cancel.',
        null when _paid => 'Your plan changes in your browser.',
        null when _offersTrial(_plan) => 'Try $trialDays days free. No card needed.',
        // Checkout charges at once, so when to pay is theirs.
        null when keep && weekEnds != null => 'Keep it for ${_yearly(_plan)}, now or when your week ends.',
        null when keep => 'Your free week is over. Keep Local YouTube for ${_yearly(_plan)}.',
        null => 'Checkout opens in your browser.',
      },
      style: soft.copyWith(fontSize: 13),
      textAlign: narrow ? TextAlign.center : null,
    );
    final go = brand.accentShadow(
      enabled: !_opening && (store == null || store.priceOf(_price) != null),
      child: TextButton.icon(
        // Waiting, it dims on the ink instead of turning to paper.
        style: p.button(brand.Tone.accent).copyWith(
          minimumSize: WidgetStatePropertyAll(Size(0, narrow ? 52 : 46)),
          backgroundColor: WidgetStateProperty.fromMap({
            WidgetState.disabled: const Color(0x1FFFFFFF),
            WidgetState.hovered: brand.accentHover,
            WidgetState.any: brand.accent,
          }),
          foregroundColor: WidgetStateProperty.fromMap({WidgetState.disabled: brand.snowSoft, WidgetState.any: brand.white}),
          iconColor: WidgetStateProperty.fromMap({WidgetState.disabled: brand.snowSoft, WidgetState.any: brand.white}),
        ),
        autofocus: true,
        onPressed: _opening || (store != null && store.priceOf(_price) == null) ? null : () => unawaited(_go()),
        iconAlignment: IconAlignment.end,
        icon: const Arrow(),
        label: Text(switch (_opening) {
          true => 'Opening…',
          false when _paid && _plan == _current => 'Manage plan',
          false when _paid => 'Move to ${_size(_plan)}',
          false when store == null && _offersTrial(_plan) => 'Try $trialDays days free',
          false when keep => 'Keep ${_size(_plan)}',
          false => 'Get ${_size(_plan)}',
        }),
      ),
    );
    Widget tile(pricing.Plan plan, {required bool row}) => _PlanTile(
      plan: plan,
      interval: _interval,
      selected: plan == _plan,
      row: row,
      onTap: _included(plan) ? null : () => setState(() => _plan = plan),
      store: store,
      trial: store == null && _offersTrial(plan),
      standing: switch (_current) {
        final current? when plan == current => _Standing.yours,
        _ when _included(plan) => _Standing.included,
        _ => null,
      },
    );
    return _inkSheet(
      context: context,
      width: _plans.length > 2 ? 720 : 540,
      // A short window scrolls the sheet rather than clipping the plans. The rest of the
      // sheet's bottom padding is inside, so the button's shadow isn't cut.
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  title,
                  style: text.headlineMedium!.copyWith(
                    fontSize: narrow ? 26 : 30,
                    letterSpacing: (narrow ? 26 : 30) * -0.03,
                    color: brand.snow,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            _closeOnInk(context),
          ]),
          if (standing != null) ...[
            const SizedBox(height: 6),
            Text(standing, style: text.titleMedium!.copyWith(fontSize: _current == null && narrow ? 15 : 17, color: brand.accentLight)),
          ],
          const SizedBox(height: 16),
          for (final perk in [
            for (final text in _planPerks) (icon: Glyphs.check, text: text, muted: false),
            if (widget.cloud)
              for (final text in _cloudPerks) (icon: Glyphs.check, text: text, muted: false)
            else if (_plan.cloud)
              (icon: Glyphs.check, text: _cloudPerks.first, muted: false)
            else
              (icon: Glyphs.close, text: 'No RSS feeds for other podcast apps', muted: true),
          ])
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: GlyphIcon(perk.icon, size: 17, color: perk.muted ? brand.snowSoft : brand.accentLight),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    perk.text,
                    style: text.bodySmall!.copyWith(fontSize: 15, color: perk.muted ? brand.snowSoft : brand.snow),
                  ),
                ),
              ]),
            ),
          const SizedBox(height: 16),
          _IntervalSwitch(value: _interval, onChanged: (v) => setState(() => _interval = v)),
          const SizedBox(height: 12),
          // Side by side while each plan has room for its name and price on
          // a line, all as tall as the tallest so the prices line up;
          // narrower, one plan to a row.
          LayoutBuilder(builder: (context, box) {
            const gap = 10.0;
            if (box.maxWidth >= 190 * _plans.length + gap * (_plans.length - 1)) {
              return IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (i, plan) in _plans.indexed) ...[
                    if (i > 0) const SizedBox(width: gap),
                    Expanded(child: tile(plan, row: false)),
                  ],
                ]),
              );
            }
            return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              for (final (i, plan) in _plans.indexed) ...[
                if (i > 0) const SizedBox(height: 8),
                tile(plan, row: true),
              ],
            ]);
          }),
          if (store != null && store.pricesFailed) ...[
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: Text('Couldn’t reach the App Store.', style: text.bodySmall!.copyWith(color: brand.dangerOnInk)),
              ),
              TextButton(
                style: _quietOnInk,
                onPressed: () => unawaited(store.loadPrices()),
                child: const Text('Try again'),
              ),
            ]),
          ],
          const SizedBox(height: 18),
          if (store != null)
            // Apple bills it, so Apple cancels and refunds it (/terms#refunds).
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Padding(padding: EdgeInsets.only(top: 1), child: GlyphIcon(Glyphs.shield, size: 18, color: brand.accentLight)),
              const SizedBox(width: 10),
              Expanded(
                child: Text.rich(
                  TextSpan(children: [
                    const TextSpan(text: 'Cancel anytime', style: TextStyle(color: brand.snow, fontWeight: FontWeight.w600)),
                    const TextSpan(text: ' in $appleSubscriptions. Apple handles refunds, at '),
                    TextSpan(
                      text: 'reportaproblem.apple.com',
                      style: const TextStyle(
                        color: brand.snow,
                        decoration: TextDecoration.underline,
                        decorationColor: Color(0x59F3F4F7),
                      ),
                      recognizer: _reportProblem,
                      mouseCursor: SystemMouseCursors.click,
                    ),
                    const TextSpan(text: '.'),
                  ]),
                  style: soft,
                ),
              ),
            ])
          else
          // The refund policy, as listenjar.com/pricing and /terms#refunds word it.
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Padding(padding: EdgeInsets.only(top: 1), child: GlyphIcon(Glyphs.shield, size: 18, color: brand.accentLight)),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(children: [
                  const TextSpan(
                    text: '30-day money-back guarantee.',
                    style: TextStyle(color: brand.snow, fontWeight: FontWeight.w600),
                  ),
                  const TextSpan(text: ' Full refund if it’s not for you — email '),
                  TextSpan(
                    text: supportEmail,
                    style: const TextStyle(
                      color: brand.snow,
                      decoration: TextDecoration.underline,
                      decorationColor: Color(0x59F3F4F7),
                    ),
                    recognizer: _writeToSupport,
                    mouseCursor: SystemMouseCursors.click,
                  ),
                  const TextSpan(text: '.'),
                ]),
                style: soft,
              ),
            ),
          ]),
          const SizedBox(height: 22),
          if (narrow)
            Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [go, const SizedBox(height: 12), note])
          else
            Row(children: [Expanded(child: note), const SizedBox(width: 16), go]),
          if (_problem case final problem?) ...[
            const SizedBox(height: 12),
            Text(problem, style: text.bodySmall!.copyWith(color: brand.dangerOnInk)),
          ],
          if (_store case final store?) ...[
            const SizedBox(height: 10),
            // What the App Store asks of a subscription's sheet: Restore
            // Purchases, and the terms and privacy policy. In the US,
            // listenjar.com may sell the plan beside it.
            // As wide as the sheet, so a narrow one centers each line.
            SizedBox(
              width: double.infinity,
              child: Wrap(
              alignment: narrow ? WrapAlignment.center : WrapAlignment.start,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  style: _quietOnInk,
                  onPressed: _restoring ? null : () => unawaited(_restore()),
                  child: Text(_restoring ? 'Restoring…' : 'Restore purchases'),
                ),
                if (store.unitedStates && !_paid)
                  TextButton(
                    style: _quietOnInk,
                    onPressed: _opening ? null : () => unawaited(_stripe()),
                    child: const Text('Or pay on listenjar.com'),
                  ),
              ],
            ),
            ),
            const SizedBox(height: 4),
            Row(mainAxisAlignment: narrow ? MainAxisAlignment.center : MainAxisAlignment.start, children: [
              TextButton(style: _linkOnInk, onPressed: () => unawaited(_openWeb('/terms')), child: const Text('Terms of Use')),
              Text('·', style: soft),
              TextButton(style: _linkOnInk, onPressed: () => unawaited(_openWeb('/privacy')), child: const Text('Privacy Policy')),
            ]),
          ],
        ]),
      ),
    );
  }

  /// Signed out: the plan goes with an account, so signing in comes first;
  /// the free week starts, or checkout opens, by itself once it's done.
  Widget _signIn() => PopScope(
    // The email form goes back to the ways in, which goes back to the plans.
    canPop: _signInStep == _SignInStep.ways,
    onPopInvokedWithResult: (popped, _) {
      if (!popped) _signInBack();
    },
    child: _inkSheet(
      context: context,
      width: 480,
      // The form draws on ink, as the plans it came from.
      child: brand.Surface(
        palette: brand.Palette.ink,
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 18),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              TextButton.icon(
                style: _quietOnInk,
                onPressed: _signInBack,
                icon: const GlyphIcon(Glyphs.back, size: 16),
                label: Text(_signInStep == _SignInStep.ways ? 'Plans' : 'Back'),
              ),
              const Spacer(),
              _closeOnInk(context),
            ]),
            const SizedBox(height: 22),
            switch (_signInStep) {
              _SignInStep.ways => _signInWays(),
              _SignInStep.email || _SignInStep.forgot => EmailForm(
                // Each step is a form of its own, the email carried over.
                key: ValueKey(_signInStep),
                account: _account,
                describe: _notSignedIn,
                flow: _signInFlow,
                forgot: _signInStep == _SignInStep.forgot,
                onForgot: () async => _signInAt(_SignInStep.forgot),
                onRemembered: _signInBack,
              ),
            },
          ]),
        ),
      ),
    ),
  );

  void _signInAt(_SignInStep step) => setState(() {
    _account.authError = null;
    _signInStep = step;
  });

  void _signInBack() => switch (_signInStep) {
    _SignInStep.ways => setState(_stay),
    _SignInStep.email => _signInAt(_SignInStep.ways),
    _SignInStep.forgot => _signInAt(_SignInStep.email),
  };

  static String _notSignedIn(Object error) => failure('Couldn’t sign in', error, other: 'Try again.');

  Widget _signInWays() {
    final (title, lede) = switch (_inApp) {
      _ when _restoreNext => (
        'Sign in to restore your plan',
        'Your plan goes with your Listenjar account. It comes back once you’re in.',
      ),
      true => (
        'Sign in to get ${_size(_plan)}',
        'Your plan goes with your Listenjar account. The App Store asks you to confirm once you’re in.',
      ),
      false when _offersTrial(_plan) => (
        'Sign in to start your free\u00A0week',
        '${_size(_plan)} is free for $trialDays days, with no card. Your week starts once you’re in.',
      ),
      false => (
        'Sign in to get ${_size(_plan)}',
        'Your plan goes with your Listenjar account. Checkout opens in your browser once you’re in.',
      ),
    };
    return SignInWays(
      account: _account,
      describe: _notSignedIn,
      flow: _signInFlow,
      onEmail: () => _signInAt(_SignInStep.email),
      title: title,
      lede: lede,
    );
  }
}

/// Monthly or yearly: one ink-tile pill, the chosen one on a white lift.
final class _IntervalSwitch extends StatelessWidget {
  const _IntervalSwitch({required this.value, required this.onChanged});
  final pricing.PlanInterval value;
  final ValueChanged<pricing.PlanInterval> onChanged;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Semantics(
      label: 'Billing period',
      child: DecoratedBox(
        decoration: const ShapeDecoration(color: brand.inkTile, shape: StadiumBorder(side: BorderSide(color: brand.inkLine))),
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (final interval in pricing.PlanInterval.values)
              TextButton(
                style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(Size(92, 38)),
                  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 18)),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  overlayColor: const WidgetStatePropertyAll(Color(0x00000000)),
                  animationDuration: brand.labelSpeed,
                  textStyle: WidgetStatePropertyAll(text.labelLarge!.copyWith(fontSize: 14)),
                  // The lift fades from its own white at alpha 0 (the Opaque Fade Rule).
                  backgroundColor: WidgetStatePropertyAll(
                    interval == value ? const Color(0x24FFFFFF) : const Color(0x00FFFFFF),
                  ),
                  foregroundColor: WidgetStateProperty.fromMap({
                    WidgetState.hovered: brand.snow,
                    WidgetState.any: interval == value ? brand.snow : brand.snowSoft,
                  }),
                  shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(
                    side: states.contains(WidgetState.focused)
                      ? const BorderSide(color: brand.accentLight, width: 2)
                      : const BorderSide(color: Color(0x008F9CFF), width: 2),
                  )),
                ),
                onPressed: () => onChanged(interval),
                child: Text(switch (interval) {
                  pricing.PlanInterval.monthly => 'Monthly',
                  pricing.PlanInterval.yearly => 'Yearly',
                }),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Where a plan stands for a listener who pays already.
enum _Standing {
  /// The plan they pay for, or were granted.
  yours,

  /// Smaller than theirs, so theirs has all of it.
  included,
}

/// One plan on the ink: its size and hours, its price for the interval, by
/// the month as on the pricing page, with what is billed under it, so plans
/// billed by the year and by the month compare at a glance. The App Store's
/// prices show as it bills them: Apple wants the billed amount to stand out,
/// and gives only a price's text. Selected, it's washed in the accent under a
/// light-periwinkle ring, its mark filled. One included in the listener's plan
/// is dimmed, and nothing happens on a tap.
final class _PlanTile extends StatefulWidget {
  const _PlanTile({
    required this.plan,
    required this.interval,
    required this.selected,
    required this.row,
    required this.onTap,
    this.store,
    this.trial = false,
    this.standing,
  });
  final pricing.Plan plan;
  final pricing.PlanInterval interval;
  final bool selected;

  /// The App Store's price list, when the plan is bought through in-app
  /// purchase: its prices, in the listener's own currency, replace Stripe's.
  final InAppPurchases? store;

  /// Laid out as a row, for a narrow sheet: what it is on the left, its
  /// price on the right.
  final bool row;

  /// Whether one tap starts its free week.
  final bool trial;

  /// Where it stands for a listener who pays already.
  final _Standing? standing;

  /// Picks it; null when it can't be picked.
  final VoidCallback? onTap;

  @override
  State<_PlanTile> createState() => _PlanTileState();
}

final class _PlanTileState extends State<_PlanTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final plan = widget.plan;
    final selected = widget.selected;
    // Local YouTube sells only yearly.
    final price = plan.price(widget.interval) ?? plan.price(pricing.PlanInterval.yearly)!;
    const tabular = [FontFeature.tabularFigures()];
    final store = widget.store;
    final standing = switch (widget.standing) {
      _Standing.yours => 'Your plan',
      _Standing.included => 'Included in your plan',
      null => null,
    };
    final (amountText, period, billed) = switch (price.interval) {
      // The App Store's price, until it's known a dash.
      pricing.PlanInterval.monthly when store != null => (store.priceOf(price) ?? '—', '/ month', 'Billed every month'),
      final yearly when store != null => (
        store.priceOf(price) ?? '—',
        '/ year',
        yearly == widget.interval ? 'Billed every year' : 'Yearly only',
      ),
      pricing.PlanInterval.monthly => (_money(price.amount, price.currency), '/ month', 'Billed every month'),
      pricing.PlanInterval.yearly => (
        _money((price.amount / 12).round(), price.currency),
        '/ month',
        '${_money(price.amount, price.currency)} billed yearly',
      ),
    };
    // Where the plan stands has a line of its own, or on the App Store build
    // the place of how it's billed.
    final per = store == null ? billed : standing ?? billed;
    final what = switch (_hours(plan)) {
      _ when !plan.cloud => 'Listenjar app only',
      final hours? => 'Audio RSS · ${hours.replaceFirst('about ', '~')}',
      null => 'Audio RSS feeds',
    };
    final name = text.titleMedium!.copyWith(fontSize: 17, color: brand.snow);
    final soft = text.bodySmall!.copyWith(color: brand.snowSoft);
    final small = soft.copyWith(fontSize: 13, fontFeatures: tabular);
    final marked = soft.copyWith(fontSize: 13, color: brand.accentLight, fontWeight: FontWeight.w600);
    final perText = Text(per, style: per == standing ? marked : small);
    final standingText = standing == null || store != null ? null : Text(standing, style: marked);
    const free = '$trialDays days free';
    final tappable = widget.onTap != null;
    TextStyle amount(double size) => text.titleLarge!.copyWith(
      fontSize: size,
      height: 1.1,
      letterSpacing: size * -0.03,
      color: brand.snow,
      fontFeatures: tabular,
    );
    // Which plan is picked: an empty ring, filled with the accent and a check.
    final mark = AnimatedContainer(
      duration: brand.quick,
      width: 22,
      height: 22,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: selected ? brand.accent : const Color(0x005165EE),
        border: Border.all(color: selected ? brand.accent : const Color(0x52FFFFFF), width: 1.5),
      ),
      child: AnimatedOpacity(
        opacity: selected ? 1 : 0,
        duration: brand.quick,
        child: const Center(child: GlyphIcon(Glyphs.check, size: 14, color: brand.white)),
      ),
    );
    return Semantics(
      selected: selected,
      button: true,
      enabled: tappable,
      child: MouseRegion(
        cursor: tappable ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) => setState(() => _hover = tappable),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Opacity(
            opacity: tappable ? 1 : 0.6,
            child: AnimatedContainer(
            duration: brand.labelSpeed,
            curve: brand.easeOutExpo,
            padding: widget.row ? const EdgeInsets.fromLTRB(14, 14, 16, 14) : const EdgeInsets.fromLTRB(18, 16, 16, 18),
            decoration: BoxDecoration(
              color: switch ((selected, _hover)) {
                (true, _) => const Color(0x385165EE),
                (false, true) => const Color(0x1AFFFFFF),
                (false, false) => brand.inkTile,
              },
              borderRadius: BorderRadius.circular(brand.radiusTile),
              border: Border.all(color: selected ? brand.accentLight : brand.inkLine, width: 1.5),
            ),
            child: widget.row
              ? Row(children: [
                  mark,
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(_size(plan), style: name),
                      const SizedBox(height: 2),
                      Text.rich(TextSpan(children: [
                        TextSpan(text: widget.trial ? '$what · ' : what, style: soft),
                        if (widget.trial) TextSpan(text: free, style: marked),
                      ])),
                      perText,
                      ?standingText,
                    ]),
                  ),
                  const SizedBox(width: 12),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(amountText, style: amount(22)),
                    const SizedBox(height: 2),
                    Text(period, style: per == standing ? marked : small),
                  ]),
                ])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Expanded(child: Text(_size(plan), style: name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                    const SizedBox(width: 6),
                    mark,
                  ]),
                  const SizedBox(height: 4),
                  Text(what, style: soft),
                  if (standingText ?? (widget.trial ? Text(free, style: marked) : null) case final line?) ...[
                    const SizedBox(height: 4),
                    line,
                  ],
                  const SizedBox(height: 20),
                  const Spacer(),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: amountText, style: amount(30)),
                      TextSpan(text: ' $period', style: soft),
                    ]),
                  ),
                  const SizedBox(height: 4),
                  perText,
                ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Asks for a podcast of the listener's own's name; null if they cancel.
/// Asks what to call a new podcast of the listener's own, offering [name].
/// Whether Listenjar also hosts it is the plan's to say, not a question.
Future<({String title, bool inCloud})?> askNewPodcast(BuildContext context, {String? name, bool cloud = false}) =>
  showDialog<({String title, bool inCloud})>(context: context, builder: (context) => _NewPodcastSheet(name: name, cloud: cloud));

final class _NewPodcastSheet extends StatefulWidget {
  const _NewPodcastSheet({this.name, required this.cloud});

  /// The name it starts with, selected to type over.
  final String? name;

  /// The plan has the Cloud: it can be made there at once.
  final bool cloud;

  @override
  State<_NewPodcastSheet> createState() => _NewPodcastSheetState();
}

final class _NewPodcastSheetState extends State<_NewPodcastSheet> {
  late final _title = TextEditingController.fromValue(switch (widget.name?.trim()) {
    final name? when name.isNotEmpty => TextEditingValue(text: name, selection: TextSelection(baseOffset: 0, extentOffset: name.length)),
    _ => TextEditingValue.empty,
  });

  @override
  void initState() {
    super.initState();
    _title.addListener(_changed);
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  void _done({bool inCloud = false}) {
    final title = _title.text.trim();
    if (title.isNotEmpty) Navigator.pop(context, (title: title, inCloud: inCloud));
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final ready = _title.text.trim().isNotEmpty;
    final narrow = _narrow(context);
    final cancel = TextButton(
      style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
      onPressed: () => Navigator.pop(context),
      child: const Text('Cancel'),
    );
    final create = widget.cloud
      ? TextButton(
          style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
          onPressed: ready ? _done : null,
          child: const Text('Create'),
        )
      : brand.accentShadow(
          enabled: ready,
          child: TextButton(
            style: p.button(brand.Tone.accent, brand.ButtonSize.sm),
            onPressed: ready ? _done : null,
            child: const Text('Create'),
          ),
        );
    final inCloud = brand.accentShadow(
      enabled: ready,
      child: TextButton.icon(
        style: p.button(brand.Tone.accent, brand.ButtonSize.sm),
        onPressed: ready ? () => _done(inCloud: true) : null,
        icon: const GlyphIcon(Glyphs.feed, size: 17),
        label: const Text('Create with RSS feed'),
      ),
    );
    return _sheet(
      context: context,
      width: 440,
      // The fields scroll and the buttons stay: with the keyboard up on a
      // phone the sheet is short, and a button pushed past its edge takes
      // no taps.
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Flexible(
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('New podcast', style: text.titleLarge),
              const SizedBox(height: 6),
              Text(
                widget.cloud
                  ? 'Any videos you pick, as one podcast. Its page searches YouTube for them. '
                    'With an RSS feed, their audio is kept, for any podcast app.'
                  : 'Any videos you pick, as one podcast. Its page searches YouTube for them.',
                style: text.bodySmall!.copyWith(color: p.fgSoft),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _title,
                autofocus: true,
                maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _done(),
                style: text.bodyMedium,
                cursorColor: p.link,
                decoration: InputDecoration(
                  hintText: 'Name it, like “Long walks”',
                  hintStyle: text.bodyMedium!.copyWith(color: p.fgFaint),
                  counterText: '',
                  filled: true,
                  fillColor: p.well,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: p.link.withValues(alpha: 0.6), width: 1.5),
                  ),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 20),
        if (narrow && widget.cloud)
          Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            inCloud,
            const SizedBox(height: 8),
            Row(children: [Expanded(child: cancel), const SizedBox(width: 8), Expanded(child: create)]),
          ])
        else if (narrow)
          Row(children: [Expanded(child: cancel), const SizedBox(width: 8), Expanded(child: create)])
        else
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            cancel,
            const SizedBox(width: 8),
            create,
            if (widget.cloud) ...[const SizedBox(width: 8), inCloud],
          ]),
      ]),
    );
  }
}

/// Making room in a full plan: the shows in the listener's Cloud by how much
/// they hold, each taken out whole. A show taken out stays followed, on
/// every device, and plays from YouTube.
Future<void> showMakeRoom(BuildContext context, {required Account account, required Feeds feeds}) => showDialog<void>(
  context: context,
  builder: (context) => _MakeRoomSheet(account: account, feeds: feeds),
);

final class _MakeRoomSheet extends StatefulWidget {
  const _MakeRoomSheet({required this.account, required this.feeds});
  final Account account;
  final Feeds feeds;

  @override
  State<_MakeRoomSheet> createState() => _MakeRoomSheetState();
}

final class _MakeRoomSheetState extends State<_MakeRoomSheet> {
  Object? _error;
  final _removing = <String>{};
  late final _shown = Listenable.merge([widget.account, widget.feeds]);

  @override
  void initState() {
    super.initState();
    unawaited(widget.account.refresh(force: true));
  }

  Future<void> _takeOut(Feed feed) async {
    setState(() {
      _removing.add(feed.id);
      _error = null;
    });
    try {
      await widget.feeds.takeOut(feed);
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _removing.remove(feed.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ListenableBuilder(
      listenable: _shown,
      builder: (context, _) {
        final text = Theme.of(context).textTheme;
        final user = widget.account.user;
        final used = user?.storageUsedBytes ?? 0;
        final limit = user?.storageLimitBytes ?? 0;
        final waiting = widget.feeds.waitingForRoom;
        final feeds = [...widget.feeds.cloud]..sort((a, b) => (b.heldBytes ?? 0).compareTo(a.heldBytes ?? 0));
        return _sheet(
          context: context,
          width: 560,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Expanded(child: Text('Make room', style: text.titleLarge)),
              // Its glyph's edge on the sheet's, as the title's is on the left.
              Transform.translate(
                offset: const Offset(10, 0),
                child: IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                  icon: GlyphIcon(Glyphs.close, size: 18, color: p.fgSoft),
                ),
              ),
            ]),
            const SizedBox(height: 8),
            if (limit > 0) ...[
              StorageMeter(used: used, limit: limit, width: double.infinity),
              const SizedBox(height: 8),
              Text(
                [
                  '${formatBytes(used)} of ${formatBytes(limit)} used',
                  if (waiting > 0) waiting == 1 ? '1 episode waiting for room' : '$waiting episodes waiting for room',
                ].join(' · '),
                style: text.bodySmall!.copyWith(
                  color: used >= limit ? p.danger : p.fg,
                  fontWeight: FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 10),
            ],
            Text(
              'A show whose RSS feed you remove stays followed and plays from YouTube; a shared video’s link opens the web app. '
              'A video’s audio counts once, however many of your shows have it.',
              style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13),
            ),
            const SizedBox(height: 16),
            if (_error case final error?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text('Couldn’t remove it: $error', style: text.bodySmall!.copyWith(color: p.danger)),
              ),
            Flexible(
              child: ClipRRect(
                borderRadius: BorderRadius.circular(brand.radiusTile),
                child: ColoredBox(
                  color: p.well,
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    children: [
                      for (final (i, feed) in feeds.indexed) ...[
                        if (i > 0) Divider(height: 1, thickness: 1, indent: 68, endIndent: 12, color: p.line),
                        _feed(context, text, feed),
                      ],
                      if (feeds.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text('Nothing uses your storage.', style: text.bodySmall!.copyWith(color: p.fgSoft)),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (biggerPlan(user!) case final bigger?) ...[
              const SizedBox(height: 18),
              _bigger(context, text, bigger),
            ],
          ]),
        );
      },
    );
  }

  /// The bigger plan, beside its offer; on a phone the offer gets the width
  /// and the button goes under it.
  Widget _bigger(BuildContext context, TextTheme text, pricing.Plan bigger) {
    final p = brand.Surface.of(context);
    final narrow = _narrow(context);
    final offer = Text('Or move to ${_size(bigger)} and keep everything.', style: text.bodySmall!.copyWith(color: p.fgSoft));
    final change = TextButton.icon(
      style: p.button(brand.Tone.ink, narrow ? brand.ButtonSize.md : brand.ButtonSize.sm),
      onPressed: () {
        Navigator.pop(context);
        unawaited(manageBilling(context));
      },
      iconAlignment: IconAlignment.end,
      icon: const Arrow(size: 16),
      label: const Text('Change plan'),
    );
    return narrow
      ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [offer, const SizedBox(height: 10), change])
      : Row(children: [Expanded(child: offer), const SizedBox(width: 12), change]);
  }

  /// A show's row, the same at every width: its cover, its name over how
  /// much it holds and what it is, and a short Remove, so on a phone the
  /// name keeps the room.
  Widget _feed(BuildContext context, TextTheme text, Feed feed) {
    final p = brand.Surface.of(context);
    final count = feed.episodeCount ?? 0;
    final episodes = count == 1 ? '1 episode' : '$count episodes';
    final kind = switch (feed.source) {
      // Put in alone when it was shared: once out, its link opens the web app.
      Source(kind: SourceKind.video) => 'Shared video',
      final source? => '${kindLabel(source.kind)} · $episodes',
      null => 'Podcast of your own · $episodes',
    };
    final library = Services.of(context).library;
    final cover = switch (feed.source) {
      final source? => library.podcastBySource(source.url)?.artworkUrl,
      null => library.ownByFeed(feed.id)?.artworkUrl,
    };
    final removing = _removing.contains(feed.id);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Row(children: [
        AnimatedOpacity(
          opacity: removing ? 0.4 : 1,
          duration: const Duration(milliseconds: 160),
          child: Artwork(url: feed.imageUrl, fallbackUrl: cover, title: feed.title, size: 44, radius: 10),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              feed.title,
              style: text.bodySmall!.copyWith(color: removing ? p.fgFaint : p.fg, fontWeight: FontWeight.w600, height: 1.3),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: formatBytes(feed.heldBytes ?? 0),
                  style: TextStyle(
                    color: removing ? p.fgFaint : p.fg,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(text: ' · $kind'),
              ]),
              style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 12.5, height: 1.35),
            ),
          ]),
        ),
        const SizedBox(width: 10),
        TextButton(
          style: whiteButton(p).copyWith(
            minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
          ),
          onPressed: removing ? null : () => unawaited(_takeOut(feed)),
          // The spinner in the word's place, so the button keeps its width.
          child: Stack(alignment: Alignment.center, children: [
            Opacity(opacity: removing ? 0 : 1, child: const Text('Remove')),
            if (removing) SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.fgFaint)),
          ]),
        ),
      ]),
    );
  }
}
