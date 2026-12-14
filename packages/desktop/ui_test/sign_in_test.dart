// Signing in with an email and password, in Settings.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest(
  'an email and password sign in, and a wrong one says so',
  before: (backend) => backend.account(email: 'sign-in@example.com', password: 'correct horse'),
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);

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

    // Plans sheet reflects the selected plan's RSS feed status (Local YouTube vs Cloud).
    final seePlans = find.widgetWithText(TextButton, 'See plans').hitTestable();
    await ui.until('See plans button', () => seePlans.evaluate().isNotEmpty);
    await ui.click(seePlans);
    await ui.until('Local YouTube perks', () => find.text('No RSS feeds for other podcast apps').evaluate().isNotEmpty);
    await ui.click(find.text('Cloud 10 GB').hitTestable());
    await ui.until('Cloud audio-only RSS perk', () => find.text('Audio-only RSS feeds for podcast apps').evaluate().isNotEmpty);
    expect(find.text('No RSS feeds for other podcast apps'), findsNothing);
  },
);
