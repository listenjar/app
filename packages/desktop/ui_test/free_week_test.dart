// Local YouTube's free week: a listener on Free starts it with one tap in the
// plans sheet, with no browser and no card, and has the plan at once. Then
// Settings says how many days are left, with no billing portal to manage, and
// the sheet sells Local YouTube to keep it.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'free-week@example.com';
const _password = 'correct horse';

void main() => uiTest(
  'one tap in the plans sheet starts the free week of Local YouTube',
  before: (backend) => backend.account(email: _email, password: _password),
  (ui) async {
    final account = ui.services.account;
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    final seePlans = find.widgetWithText(TextButton, 'See plans').hitTestable();
    await ui.until('signed in on Free', () => seePlans.evaluate().isNotEmpty);
    expect(account.user?.trial?.available, isTrue);

    // The sheet offers the week on Local YouTube, which it opens on.
    await ui.click(seePlans);
    final tryFree = find.text('Try 7 days free').hitTestable();
    await ui.until('the free week offered', () => tryFree.evaluate().isNotEmpty);
    expect(find.text('Try 7 days free. No card needed.'), findsOneWidget);
    expect(find.text('7 days free'), findsOneWidget);

    await ui.click(tryFree);
    await ui.until('on Local YouTube', () => account.user?.plan == Plan.paid);
    await ui.until('the sheet gone', () => tryFree.evaluate().isEmpty);
    expect(find.textContaining('Your free week of Local YouTube starts now'), findsOneWidget);
    expect(account.user?.trial?.available, isFalse);

    // Settings counts the days, and sells the plan rather than managing it.
    final left = find.textContaining('7 days left in your free week');
    await ui.until('the days left', () => left.evaluate().isNotEmpty);
    expect(find.text('Manage plan'), findsNothing);
    await ui.click(seePlans);
    final keep = find.text('Keep Local YouTube').hitTestable();
    await ui.until('Local YouTube to keep', () => keep.evaluate().isNotEmpty);
    expect(find.textContaining('7 days left in your free week. Keep Local YouTube for \$'), findsOneWidget);
    expect(find.text('Try 7 days free'), findsNothing);
  },
);
