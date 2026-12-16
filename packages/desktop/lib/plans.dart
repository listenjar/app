// Plans in the window: which plan the listener is on and how much of its
// storage they use, the sheet that sends them to Stripe Checkout, which the
// API makes for the signed-in listener (prices from lib/pricing, `moon run
// app:codegen`), the sheet that makes
// room when the storage is full, and naming a podcast of their own. The
// backend decides what a plan allows (public.yaml); this only shows it.
//
// Free is the whole podcast player, single YouTube videos included, on this
// device. Every plan adds YouTube: following playlists and channels, and
// podcasts of the listener's own, with the library on every device. RSS
// 10 GB and RSS 100 GB add Listenjar RSS: a show the listener gets an RSS
// feed for keeps its audio (in code, it is in their Cloud), for any podcast
// app, and their own podcasts come to every device too.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'account.dart';
import 'backend/api.dart';
import 'cloud.dart' show failure;
import 'feeds.dart';
import 'links.dart';
import 'marks.dart';
import 'pricing/catalog.dart' as pricing;
import 'sign_in_form.dart';
import 'stripe_page.dart' if (dart.library.js_interop) 'stripe_page_web.dart';
import 'support.dart';
import 'theme.dart' as brand;
import 'ui.dart' show Artwork, Services;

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

/// Opens the billing portal in the browser, to change or cancel the plan.
Future<void> manageBilling(BuildContext context) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final account = Services.of(context).account;
  try {
    await _openStripe(account, messenger, await _portalUrl(account));
  } catch (e) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(failure('Couldn’t open your plan', e, other: 'Try again.'))));
  }
}

/// A quiet button on paper or mist: white, deep paper under the pointer.
ButtonStyle whiteButton() => brand.button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
  backgroundColor: WidgetStateProperty.fromMap({
    WidgetState.hovered: brand.paperDeep,
    WidgetState.any: brand.white,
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
    final fraction = limit <= 0 ? 0.0 : (used / limit).clamp(0.0, 1.0);
    return Semantics(
      label: 'Storage',
      value: '${(fraction * 100).round()}%',
      child: Container(
        width: width,
        height: 6,
        decoration: BoxDecoration(color: brand.paperDeep, borderRadius: BorderRadius.circular(3)),
        alignment: Alignment.centerLeft,
        child: FractionallySizedBox(
          // A sliver shows even a little use.
          widthFactor: used > 0 ? fraction.clamp(0.03, 1.0) : 0,
          child: Container(
            decoration: BoxDecoration(
              color: fraction >= 1 ? brand.danger : brand.accent,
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
    final text = Theme.of(context).textTheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: danger ? brand.white : brand.mist,
        borderRadius: BorderRadius.circular(brand.radiusTile),
        boxShadow: danger ? const [brand.shadowSoft] : null,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 18, 18),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: text.titleMedium!.copyWith(fontSize: 15, color: danger ? brand.danger : brand.fg)),
              const SizedBox(height: 4),
              Text(body, style: text.bodySmall!.copyWith(color: brand.fgSoft)),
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
  final narrow = _narrow(context);
  return Dialog(
    backgroundColor: brand.white,
    surfaceTintColor: brand.white,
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

/// The sheet of plans: pick one and how often to pay, then pay on Stripe
/// Checkout in the browser, signing in here first if need be. [title] says
/// why it opened; [cloud] when it's for something only Listenjar RSS does,
/// which leaves Local YouTube out. Someone who pays already (on Local YouTube) changes plans
/// in the billing portal instead.
Future<void> showPlans(BuildContext context, {String title = 'Whole channels, with a plan', bool cloud = false}) => showDialog<void>(
  context: context,
  builder: (_) => _PlansSheet(title: title, cloud: cloud, account: Services.of(context).account),
);

/// What Listenjar RSS adds to every plan's perks, as the pricing page puts it.
const _cloudPerks = [
  'Audio-only RSS feeds for podcast apps',
  'Podcasts of your own on every device',
  'Storage counts YouTube audio only, never classic podcasts',
];

final class _PlansSheet extends StatefulWidget {
  const _PlansSheet({required this.title, required this.cloud, required this.account});
  final String title;
  final bool cloud;
  final Account account;

  @override
  State<_PlansSheet> createState() => _PlansSheetState();
}

final class _PlansSheetState extends State<_PlansSheet> {
  late final _plans = [for (final p in pricing.plans) if (p.cloud || !widget.cloud) p];
  var _interval = pricing.PlanInterval.monthly;
  late var _plan = _plans.first;

  /// Signing in first, to go on to checkout once that's done.
  var _signingIn = false;

  /// Waiting on the API for Stripe's page.
  var _opening = false;

  /// Why the last try didn't open Stripe's page.
  String? _problem;

  /// The guarantee's address writes to support.
  late final _writeToSupport = TapGestureRecognizer()..onTap = () => unawaited(contactSupport(context));

  Account get _account => widget.account;
  bool get _paid => isPaid(_account.user);

  // Local YouTube is yearly only: picked on Monthly, it checks out yearly.
  pricing.PlanPrice get _price => _plan.price(_interval) ?? _plan.price(pricing.PlanInterval.yearly)!;

  @override
  void initState() {
    super.initState();
    _account.addListener(_accountChanged);
  }

  @override
  void dispose() {
    _writeToSupport.dispose();
    _account.removeListener(_accountChanged);
    super.dispose();
  }

  void _accountChanged() {
    if (_signingIn && _account.user != null) {
      _signingIn = false;
      unawaited(_go());
    }
    setState(() {});
  }

  /// Stripe Checkout for the plan, or the billing portal for someone who
  /// pays already, in the browser; signed out, the sign-in comes first.
  Future<void> _go() async {
    if (_account.user == null) {
      setState(() {
        _signingIn = true;
        _problem = null;
      });
      return;
    }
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

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    if (_signingIn) return _signIn();
    final narrow = _narrow(context);
    final soft = text.bodySmall!.copyWith(color: brand.snowSoft);
    final note = Text(
      _paid ? 'Your plan changes in your browser.' : 'Checkout opens in your browser.',
      style: soft.copyWith(fontSize: 13),
      textAlign: narrow ? TextAlign.center : null,
    );
    final go = brand.accentShadow(
      enabled: !_opening,
      child: TextButton.icon(
        // Waiting, it dims on the ink instead of turning to paper.
        style: brand.button(brand.Tone.accent).copyWith(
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
        onPressed: _opening ? null : () => unawaited(_go()),
        iconAlignment: IconAlignment.end,
        icon: const Arrow(),
        label: Text(switch (_opening) {
          true => 'Opening…',
          false when _paid => 'Move to ${_size(_plan)}',
          false => 'Get ${_size(_plan)}',
        }),
      ),
    );
    Widget tile(pricing.Plan plan, {required bool row}) => _PlanTile(
      plan: plan,
      interval: _interval,
      selected: plan == _plan,
      row: row,
      onTap: () => setState(() => _plan = plan),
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
                  widget.title,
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
          const SizedBox(height: 18),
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
        ]),
      ),
    );
  }

  /// Signed out: the plan goes with an account, so signing in comes first;
  /// checkout opens by itself once it's done.
  Widget _signIn() => _inkSheet(
    context: context,
    width: 480,
    // The form draws on ink, as the plans it came from.
    child: brand.Surface(
      palette: brand.Palette.ink,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 18),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            TextButton.icon(
              style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
              onPressed: () => setState(() => _signingIn = false),
              icon: const GlyphIcon(Glyphs.back, size: 16),
              label: const Text('Plans'),
            ),
            const Spacer(),
            _closeOnInk(context),
          ]),
          const SizedBox(height: 18),
          SignInForm(
            account: _account,
            describe: (error) => failure('Couldn’t sign in', error, other: 'Try again.'),
            why: (
              'Sign in to get ${_size(_plan)}',
              'Your plan goes with your Listenjar account. Checkout opens in your browser once you’re in.',
            ),
          ),
        ]),
      ),
    ),
  );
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

/// One plan on the ink: its size and hours, its price for the interval.
/// Selected, it's washed in the accent under a light-periwinkle ring, its
/// mark filled.
final class _PlanTile extends StatefulWidget {
  const _PlanTile({required this.plan, required this.interval, required this.selected, required this.row, required this.onTap});
  final pricing.Plan plan;
  final pricing.PlanInterval interval;
  final bool selected;

  /// Laid out as a row, for a narrow sheet: what it is on the left, its
  /// price on the right.
  final bool row;
  final VoidCallback onTap;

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
    final per = switch (price.interval) {
      _ when price.interval != widget.interval => 'Yearly only',
      pricing.PlanInterval.monthly => 'Billed every month',
      pricing.PlanInterval.yearly => '${_money((price.amount / 12).round(), price.currency)} a month, billed yearly',
    };
    final period = switch (price.interval) {
      pricing.PlanInterval.monthly => '/ month',
      pricing.PlanInterval.yearly => '/ year',
    };
    final what = switch (_hours(plan)) {
      _ when !plan.cloud => 'Listenjar app only',
      final hours? => 'Audio RSS · ${hours.replaceFirst('about ', '~')}',
      null => 'Audio RSS feeds',
    };
    final name = text.titleMedium!.copyWith(fontSize: 17, color: brand.snow);
    final soft = text.bodySmall!.copyWith(color: brand.snowSoft);
    final small = soft.copyWith(fontSize: 13, fontFeatures: tabular);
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
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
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
                      Text(what, style: soft),
                      Text(per, style: small),
                    ]),
                  ),
                  const SizedBox(width: 12),
                  Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    Text(_money(price.amount, price.currency), style: amount(22)),
                    const SizedBox(height: 2),
                    Text(period, style: small),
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
                  const SizedBox(height: 20),
                  const Spacer(),
                  Text.rich(
                    TextSpan(children: [
                      TextSpan(text: _money(price.amount, price.currency), style: amount(30)),
                      TextSpan(text: ' $period', style: soft),
                    ]),
                  ),
                  const SizedBox(height: 4),
                  Text(per, style: small),
                ]),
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
    final text = Theme.of(context).textTheme;
    final ready = _title.text.trim().isNotEmpty;
    final narrow = _narrow(context);
    final cancel = TextButton(
      style: brand.button(brand.Tone.quiet, brand.ButtonSize.sm),
      onPressed: () => Navigator.pop(context),
      child: const Text('Cancel'),
    );
    final create = widget.cloud
      ? TextButton(
          style: brand.button(brand.Tone.quiet, brand.ButtonSize.sm),
          onPressed: ready ? _done : null,
          child: const Text('Create'),
        )
      : brand.accentShadow(
          enabled: ready,
          child: TextButton(
            style: brand.button(brand.Tone.accent, brand.ButtonSize.sm),
            onPressed: ready ? _done : null,
            child: const Text('Create'),
          ),
        );
    final inCloud = brand.accentShadow(
      enabled: ready,
      child: TextButton.icon(
        style: brand.button(brand.Tone.accent, brand.ButtonSize.sm),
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
                style: text.bodySmall!.copyWith(color: brand.fgSoft),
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
                cursorColor: brand.accent,
                decoration: InputDecoration(
                  hintText: 'Name it, like “Long walks”',
                  hintStyle: text.bodyMedium!.copyWith(color: brand.fgFaint),
                  counterText: '',
                  filled: true,
                  fillColor: brand.paper,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(color: brand.line),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(color: brand.accent.withValues(alpha: 0.6), width: 1.5),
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
  Widget build(BuildContext context) => ListenableBuilder(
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
                icon: const GlyphIcon(Glyphs.close, size: 18, color: brand.fgSoft),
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
                color: used >= limit ? brand.danger : brand.fg,
                fontWeight: FontWeight.w500,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 10),
          ],
          Text(
            'A show whose RSS feed you remove stays followed and plays from YouTube; a shared video’s link opens the web app. '
            'A video’s audio counts once, however many of your shows have it.',
            style: text.bodySmall!.copyWith(color: brand.fgSoft, fontSize: 13),
          ),
          const SizedBox(height: 16),
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text('Couldn’t remove it: $error', style: text.bodySmall!.copyWith(color: brand.danger)),
            ),
          Flexible(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(brand.radiusTile),
              child: ColoredBox(
                color: brand.paper,
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final (i, feed) in feeds.indexed) ...[
                      if (i > 0) const Divider(height: 1, thickness: 1, indent: 68, endIndent: 12, color: brand.line),
                      _feed(context, text, feed),
                    ],
                    if (feeds.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text('Nothing uses your storage.', style: text.bodySmall!.copyWith(color: brand.fgSoft)),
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

  /// The bigger plan, beside its offer; on a phone the offer gets the width
  /// and the button goes under it.
  Widget _bigger(BuildContext context, TextTheme text, pricing.Plan bigger) {
    final narrow = _narrow(context);
    final offer = Text('Or move to ${_size(bigger)} and keep everything.', style: text.bodySmall!.copyWith(color: brand.fgSoft));
    final change = TextButton.icon(
      style: brand.button(brand.Tone.ink, narrow ? brand.ButtonSize.md : brand.ButtonSize.sm),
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
              style: text.bodySmall!.copyWith(color: removing ? brand.fgFaint : brand.fg, fontWeight: FontWeight.w600, height: 1.3),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 2),
            Text.rich(
              TextSpan(children: [
                TextSpan(
                  text: formatBytes(feed.heldBytes ?? 0),
                  style: TextStyle(
                    color: removing ? brand.fgFaint : brand.fg,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                TextSpan(text: ' · $kind'),
              ]),
              style: text.bodySmall!.copyWith(color: brand.fgSoft, fontSize: 12.5, height: 1.35),
            ),
          ]),
        ),
        const SizedBox(width: 10),
        TextButton(
          style: whiteButton().copyWith(
            minimumSize: const WidgetStatePropertyAll(Size(0, 44)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
          ),
          onPressed: removing ? null : () => unawaited(_takeOut(feed)),
          // The spinner in the word's place, so the button keeps its width.
          child: Stack(alignment: Alignment.center, children: [
            Opacity(opacity: removing ? 0 : 1, child: const Text('Remove')),
            if (removing) const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: brand.fgFaint)),
          ]),
        ),
      ]),
    );
  }
}
