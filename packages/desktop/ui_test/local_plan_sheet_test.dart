// On Local YouTube, the plans sheet says that's the listener's plan and opens
// on it, its button managing it, with no free week; either RSS plan is a move
// up.
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'local-plan-sheet@example.com';
const _password = 'correct horse';

void main() => uiTest(
  'on Local YouTube the plans sheet marks it as theirs and offers the RSS plans',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid),
  (ui) async {
    Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(button('Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    appNavigation.openPlans();
    final yours = find.text('You’re on Local YouTube.').hitTestable();
    await ui.until('their plan said', () => yours.evaluate().isNotEmpty);
    expect(find.text('Your plan'), findsOneWidget);
    expect(find.text('Included in your plan'), findsNothing);
    expect(button('Manage plan'), findsOneWidget);
    expect(find.textContaining('7 days free'), findsNothing);

    await ui.click(find.text('RSS 10 GB').hitTestable());
    await ui.until('the move up', () => button('Move to RSS 10 GB').evaluate().isNotEmpty);
    await ui.click(find.text('Local YouTube').hitTestable());
    await ui.until('their own plan again', () => button('Manage plan').evaluate().isNotEmpty);
  },
);
