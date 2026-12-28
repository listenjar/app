// From listenjar.com/pricing, signed out: the plans open on the plan and
// billing its button names, and signing in says what comes next, Checkout or
// the free week. Tapping Try 7 days free, the listener signs in to an account
// on RSS 10 GB: the plans sheet says that's their plan, Local YouTube is in it
// and can't be picked, no free week starts, and only RSS 100 GB is a move.
// Their own plan's button manages it.
import 'dart:async';

import 'package:desktop/shared_links.dart' show openLink;
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart' show WebViewPlatform;

import 'harness/harness.dart';
import 'harness/sign_in.dart';
import 'harness/web_page.dart';

const _client = 'paying-sheet';
const _email = 'paying-sheet@example.com';
const _password = 'correct horse';

void main() => uiTest(
  'signed in from the pricing page, an RSS listener is told their plan, with nothing smaller to move to',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10 * 1000 * 1000 * 1000),
  counted: (client: _client, asks: false),
  (ui) async {
    final account = ui.services.account;

    // Signing up by email has Cloudflare's check in one.
    WebViewPlatform.instance = WebPage();

    // Its sheet stays open, and so does what opened it.
    Future<void> fromPricing(String query, String opensOn) async {
      unawaited(openLink(ui.tester.element(find.byType(Navigator).first), Uri.parse('https://listenjar.com/pricing$query')));
      await ui.until('$opensOn, from “$query”', () => button(opensOn).evaluate().isNotEmpty);
    }

    // A link that names no plan, or one there isn't, opens them as ever: on
    // the free week, billed monthly.
    final tryFree = button('Try 7 days free');
    for (final query in ['', '?price=listenjar_5gb_weekly']) {
      await fromPricing(query, 'Try 7 days free');
      expect(find.text('\$5.99 / month'), findsOneWidget, reason: 'monthly prices');
      await ui.click(find.byTooltip('Close').hitTestable());
    }

    // A plan with no free week, by the year: Checkout follows signing in.
    await fromPricing('?price=listenjar_100gb_yearly', 'Get RSS 100 GB');
    expect(find.text('\$99 billed yearly'), findsOneWidget);
    await ui.click(button('Get RSS 100 GB'));
    await ui.until('the ways in', () => button('Continue with Google').evaluate().isNotEmpty);
    expect(find.text('Sign in to get RSS 100 GB'), findsOneWidget);
    expect(find.textContaining('Checkout opens in your browser once you’re in.'), findsOneWidget);

    // The free week starts right after it instead, with no card.
    // Back from the email form is the ways in, and from there the plans.
    await ui.emailForm();
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the ways in again', () => button('Continue with email').evaluate().isNotEmpty);
    await ui.click(button('Plans'));
    await ui.click(find.text('Local YouTube').hitTestable());
    await ui.click(tryFree);
    await ui.until('the ways in', () => button('Continue with Google').evaluate().isNotEmpty);
    expect(find.text('Sign in to start your free\u00A0week'), findsOneWidget);
    expect(find.text('Local YouTube is free for 7 days, with no card. Your week starts once you’re in.'), findsOneWidget);
    expect(find.textContaining(RegExp('checkout', caseSensitive: false)), findsNothing);
    await ui.signInByEmail(_email, _password);

    // Their plan, said and marked; Local YouTube in it.
    final yours = find.text('You’re on RSS 10 GB.').hitTestable();
    await ui.until('their plan said', () => yours.evaluate().isNotEmpty);
    expect(find.text('Your plan'), findsOneWidget);
    expect(find.text('Included in your plan'), findsOneWidget);
    expect(button('Manage plan'), findsOneWidget);
    expect(find.textContaining('7 days free'), findsNothing);
    expect(find.textContaining('Move to'), findsNothing);
    expect(account.user?.trial, isNull, reason: 'no free week for a plan that has it all');
    expect(account.user?.storageLimitBytes, 10 * 1000 * 1000 * 1000);

    // Local YouTube can't be picked; RSS 100 GB is a move up.
    await ui.click(find.text('Local YouTube').hitTestable());
    expect(button('Manage plan'), findsOneWidget);
    expect(find.textContaining('Move to'), findsNothing);
    await ui.click(find.text('RSS 100 GB').hitTestable());
    await ui.until('the move up', () => button('Move to RSS 100 GB').evaluate().isNotEmpty);

    // Counted: the plans each time they opened, with the plan they opened on,
    // and each time they asked to sign in, with the plan picked.
    final counted = await ui.heard('it counted', () => told(_client), (t) => t.events.where((e) => e.name.startsWith('plan')).length == 5);
    final local = {'from': 'pricing_page', 'plan': 'Local YouTube', 'price': 'listenjar_local_yearly'};
    final large = {'from': 'pricing_page', 'plan': 'RSS 100 GB', 'price': 'listenjar_100gb_yearly'};
    expect([for (final e in counted.events) if (e.name.startsWith('plan')) [e.name, e.properties]], [
      ['plans_opened', local],
      ['plans_opened', local],
      ['plans_opened', large],
      ['plan_sign_in_shown', large],
      ['plan_sign_in_shown', local],
    ]);
  },
);
