// Making an account and coming back to it, in Settings: the ways in, then a
// form of its own for an email and a password. Cloudflare's check that a
// person is there (listenjar.com/auth/app-check) stays out of sight until it
// wants them.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart' show WebViewWidget;
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart' show WebViewPlatform;

import 'harness/harness.dart';
import 'harness/sign_in.dart';
import 'harness/web_page.dart';

const _channel = 'ListenjarTurnstile';

/// The one the tests' stand-in for Cloudflare takes (turnstile-mock).
const _token = 'turnstile-mock-success-token';

void main() => uiTest(
  'a new listener signs up with an email, and one who comes back signs in',
  before: (backend) => backend.account(email: 'sign-in@example.com', password: 'correct horse'),
  (ui) async {
    final cloudflare = WebPage();
    WebViewPlatform.instance = cloudflare;
    bool said(String text) => find.textContaining(text, findRichText: true).hitTestable().evaluate().isNotEmpty;

    // Nobody has signed in here: it's an account to make, and what comes with
    // one is said once, whichever way it's made.
    await ui.settings(SettingsPane.account);
    await ui.until('the ways in', () => said('Create your account'));
    expect(said('Follow whole YouTube channels, free for 7\u00A0days. No card needed.'), isTrue);
    final ways = [for (final way in ['Google', 'Apple', 'email']) ui.tester.getRect(button('Continue with $way'))];
    expect(ways.map((r) => r.top), [...ways.map((r) => r.top)]..sort(), reason: 'Google first, email last');
    expect(ways.map((r) => r.size).toSet(), hasLength(1), reason: 'each as big as the others');
    expect(
      find.textContaining(
        'By continuing, you agree to Listenjar’s Terms of Service and Privacy Policy. '
        'We’ll send you an email or two about Listenjar. You can unsubscribe any time.',
        findRichText: true,
      ),
      findsOneWidget,
    );

    await ui.click(button('Continue with email'));
    await ui.until('the form', () => said('Sign up with your email') && fields.evaluate().length == 2);
    expect(ui.tester.widget<TextField>(fields.first).focusNode!.hasFocus, isTrue, reason: 'ready to type the email');
    expect(cloudflare.url!.queryParameters, {'box': 'when-needed', 'theme': 'light'});
    double box() => ui.tester.getSize(find.byType(WebViewWidget)).height;
    expect(box(), 1, reason: 'out of sight');

    await ui.typeAccount('new-here@example.com', 'short');
    await ui.click(button('Create account'));
    await ui.until('the refusal', () => said('Use at least 8 characters for your password.'));

    // On a small phone the field being typed in and the button stay over the
    // keyboard, which leaves the form 340 points.
    final view = ui.tester.view;
    final window = view.physicalSize / view.devicePixelRatio;
    await ui.window(const Size(360, 640));
    view.viewInsets = FakeViewPadding(bottom: 300 * view.devicePixelRatio);
    await ui.until('the button over the keyboard', () => switch (button('Create account').evaluate().isNotEmpty) {
      true => ui.tester.getRect(button('Create account')).bottom <= 340 && ui.tester.getRect(find.byType(TextField).last).top >= 0,
      false => false,
    });
    view.resetViewInsets();
    await ui.window(window);

    // Cloudflare wants a press: its box is in the form, and the sign-up waits
    // for it.
    await ui.typeAccount('new-here@example.com', 'correct horse');
    await ui.click(button('Create account'));
    cloudflare.tells(_channel, {'needed': true, 'height': 65});
    await ui.until('the box', () => said('Waiting for Cloudflare’s check…'));
    expect(box(), 65);
    cloudflare.tells(_channel, {'token': _token});
    await ui.until('the email sent', () => said('Check your email'));
    expect(said('new-here@example.com'), isTrue);

    // Back to the ways in, now for someone who has an account.
    await ui.click(button('Back to sign in'));
    await ui.until('the form to sign in with', () => said('Sign in with your email'));
    expect(ui.tester.widget<TextField>(fields.first).controller!.text, 'new-here@example.com');
    await ui.click(button('Back'));
    await ui.until('the ways in again', () => said('Welcome back') && said('Sign in the same way you signed up.'));

    await ui.signInByEmail('sign-in@example.com', 'wrong horse');
    await ui.until('the refusal', () => said('email and password don’t match'));
    await ui.typeAccount('sign-in@example.com', 'correct horse');
    await ui.click(button('Sign in'));
    final name = find.byWidgetPredicate((w) => w is Text && w.data == 'sign-in@example.com');
    await ui.until('the account', () => name.evaluate().isNotEmpty);
    expect(button('Sign in'), findsNothing);

    // Plans sheet reflects the selected plan's RSS feed status (Local YouTube vs RSS).
    await ui.until('See plans button', () => button('See plans').evaluate().isNotEmpty);
    await ui.click(button('See plans'));
    await ui.until('Local YouTube perks', () => find.text('No RSS feeds for other podcast apps').evaluate().isNotEmpty);
    await ui.click(find.text('RSS 10 GB').hitTestable());
    await ui.until('RSS 10 GB audio-only RSS perk', () => find.text('Audio-only RSS feeds for podcast apps').evaluate().isNotEmpty);
    expect(find.text('No RSS feeds for other podcast apps'), findsNothing);
  },
);
