// Local YouTube's free week: a listener on Free starts it with one tap in the
// plans sheet, with no browser and no card, and has the plan at once. The app
// says it's on, until which day, with nothing to pay now, and leads to a first
// YouTube channel. Settings and the plans say the same for as long as it
// lasts, and still sell Local YouTube to keep it.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _client = 'free-week';
const _email = 'free-week@example.com';
const _password = 'correct horse';

/// A week from now, as the app says a day: "Monday, Jan 4".
String _weekFromNow() {
  const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final day = DateTime.now().add(const Duration(days: 7));
  return '${days[day.weekday - 1]}, ${months[day.month - 1]} ${day.day}';
}

void main() => uiTest(
  'one tap in the plans sheet starts the free week of Local YouTube, which the app then says is on',
  before: (backend) => backend.account(email: _email, password: _password),
  counted: (client: _client, asks: false),
  (ui) async {
    final account = ui.services.account;
    final field = find.byType(TextField).hitTestable();
    Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(button('Sign in'));
    await ui.until('signed in on Free', () => button('See plans').evaluate().isNotEmpty);
    expect(account.user?.trial?.available, isTrue);

    // The sheet offers the week on Local YouTube, which it opens on.
    await ui.click(button('See plans'));
    final tryFree = button('Try 7 days free');
    await ui.until('the free week offered', () => tryFree.evaluate().isNotEmpty);
    expect(find.text('Try 7 days free. No card needed.'), findsOneWidget);
    expect(find.text('7 days free'), findsOneWidget);

    // Started, it says so: until when, nothing to pay, and what to do first.
    final until = _weekFromNow();
    await ui.click(tryFree);
    final on = find.text('Your free week is on').hitTestable();
    await ui.until('the week said to be on', () => on.evaluate().isNotEmpty);
    expect(account.user?.plan, Plan.paid);
    expect(account.user?.trial?.available, isFalse);
    expect(tryFree, findsNothing);
    expect(find.text('Local YouTube is yours until $until. There’s nothing to pay now.'), findsOneWidget);
    expect(find.text('Your free week ends by itself. Keep Local YouTube for \$29.99 a year if you like it.'), findsOneWidget);

    // One press from a first channel: Search, on YouTube.
    await ui.click(find.text('Find a YouTube channel').hitTestable());
    expect(on, findsNothing);
    final search = find.widgetWithText(TextField, 'Videos, channels, playlists, or a YouTube link').hitTestable();
    await ui.until('Search on YouTube', () => search.evaluate().isNotEmpty);

    // Settings says the same, and leads there too until a channel is followed.
    await ui.sidebar('Settings');
    final said = 'Your free week is on until $until. There’s nothing to pay now.';
    await ui.until('the week in Settings', () => find.text(said).hitTestable().evaluate().isNotEmpty);
    expect(button('Find a YouTube channel'), findsOneWidget);
    expect(find.text('Manage plan'), findsNothing);

    // The plans say it before they sell Local YouTube, which can be paid for
    // at any time.
    await ui.click(button('See plans'));
    await ui.until('Local YouTube to keep', () => button('Keep Local YouTube').evaluate().isNotEmpty);
    expect(on, findsOneWidget);
    expect(find.text('Until $until. There’s nothing to pay now.'), findsOneWidget);
    expect(find.text('Keep it for \$29.99 a year, now or when your week ends.'), findsOneWidget);
    expect(tryFree, findsNothing);

    // Each time the plans opened is counted; signed in, no sign-in step was.
    final counted = await ui.heard('the plans counted', () => told(_client), (t) => t.events.where((e) => e.name == 'plans_opened').length == 2);
    expect([for (final e in counted.events) if (e.name.startsWith('plan')) [e.name, e.properties]], [
      for (var i = 0; i < 2; i++)
        ['plans_opened', {'from': 'settings', 'plan': 'Local YouTube', 'price': 'listenjar_local_yearly'}],
    ]);
  },
);
