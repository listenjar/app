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
  },
);
