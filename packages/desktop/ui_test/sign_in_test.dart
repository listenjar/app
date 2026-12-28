// Signing in with an email and password, in Settings, and what making an
// account there says first.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart' show WebViewPlatform;

import 'harness/harness.dart';
import 'harness/web_page.dart';

void main() => uiTest(
  'an email and password sign in, and a wrong one says so',
  before: (backend) => backend.account(email: 'sign-in@example.com', password: 'correct horse'),
  (ui) async {
    // The new account's form has Cloudflare's check in one.
    WebViewPlatform.instance = WebPage();
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);

    // Apple's and Google's buttons make accounts here, as Create account does
    // on its own form: both say what a new account accepts and is sent.
    final terms = find.textContaining('By continuing, you agree', findRichText: true);
    final emails = find.text('We’ll send you an email or two about Listenjar. You can unsubscribe any time.');
    expect(terms, findsOneWidget);
    expect(emails, findsOneWidget);
    await ui.click(find.widgetWithText(TextButton, 'Create an account'));
    await ui.until('the new account’s form', () => find.widgetWithText(TextButton, 'Create account').evaluate().isNotEmpty);
    expect(terms, findsOneWidget);
    expect(emails, findsOneWidget);
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the form again', () => find.widgetWithText(TextButton, 'Create an account').evaluate().isNotEmpty);

    Future<void> signIn(String password) async {
      await ui.tester.enterText(field.first, 'sign-in@example.com');
      await ui.tester.enterText(field.last, password);
      await ui.tester.pump();
      await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    }

    await signIn('wrong horse');
    await ui.until('the refusal', () => find.textContaining('email and password don’t match').evaluate().isNotEmpty);

    await signIn('correct horse');
    final name = find.byWidgetPredicate((w) => w is Text && w.data == 'sign-in@example.com');
    await ui.until('the account', () => name.evaluate().isNotEmpty);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsNothing);

    // Plans sheet reflects the selected plan's RSS feed status (Local YouTube vs RSS).
    final seePlans = find.widgetWithText(TextButton, 'See plans').hitTestable();
    await ui.until('See plans button', () => seePlans.evaluate().isNotEmpty);
    await ui.click(seePlans);
    await ui.until('Local YouTube perks', () => find.text('No RSS feeds for other podcast apps').evaluate().isNotEmpty);
    await ui.click(find.text('RSS 10 GB').hitTestable());
    await ui.until('RSS 10 GB audio-only RSS perk', () => find.text('Audio-only RSS feeds for podcast apps').evaluate().isNotEmpty);
    expect(find.text('No RSS feeds for other podcast apps'), findsNothing);
  },
);
