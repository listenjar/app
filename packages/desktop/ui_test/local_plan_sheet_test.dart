// On Local YouTube, the plans sheet says that's the listener's plan and opens
// on it, its button managing it, with no free week; either RSS plan is a move
// up. Every plan says what it costs by the month, on a computer and a phone.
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

    // Local YouTube, billed only by the year, reads as cheap as it is beside
    // plans billed by the month: the same under either switch.
    for (final size in const [Size(1200, 800), Size(390, 844)]) {
      await ui.window(size);
      for (final (interval, prices) in [
        ('Yearly', [('\$2.50', '\$29.99 billed yearly'), ('\$4.92', '\$59 billed yearly'), ('\$8.25', '\$99 billed yearly')]),
        ('Monthly', [('\$2.50', '\$29.99 billed yearly'), ('\$5.99', 'Billed every month'), ('\$9.99', 'Billed every month')]),
      ]) {
        await ui.click(find.widgetWithText(TextButton, interval));
        for (final (price, billed) in prices) {
          expect(find.textContaining(price), findsOneWidget, reason: '$price, $interval, $size');
          expect(find.text(billed), findsWidgets, reason: '$billed, $interval, $size');
        }
        expect(find.textContaining('/ month'), findsNWidgets(3), reason: '$interval, $size');
        expect(find.textContaining('/ year'), findsNothing);
      }
    }
  },
);
