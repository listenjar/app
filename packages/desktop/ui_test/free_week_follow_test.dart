// On Free, Follow on a YouTube playlist opens the plans. The free week started
// there leads back to it: one press follows that playlist, and Settings, which
// led to a first one until then, sells the plan.
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'free-week-follow@example.com';
const _password = 'correct horse';
const _playlist = 'PLfreeweekaaaaaaaa';

void main() => uiTest(
  'the free week started from Follow goes on to follow what the listener was on',
  size: const Size(390, 844),
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: 'afreeweek01', title: 'Two seconds')]);
    await backend.account(email: _email, password: _password);
  },
  (ui) async {
    await ui.services.account.signInWithPassword(_email, _password);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the playlist', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final tryFree = find.widgetWithText(TextButton, 'Try 7 days free').hitTestable();
    await ui.until('the free week offered', () => tryFree.evaluate().isNotEmpty);
    expect(find.text('Follow playlists and channels'), findsOneWidget);
    await ui.click(tryFree);

    // What they wanted is the way on, in place of finding a channel.
    final goOn = find.descendant(of: find.byType(FilledButton), matching: find.textContaining('Follow “')).hitTestable();
    await ui.until('the week on', () => find.text('Your free week is on').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Find a YouTube channel'), findsNothing);
    expect(ui.services.library.podcasts.where((p) => p.followed), isEmpty);
    await ui.click(goOn);
    await ui.until('it followed', () => ui.services.library.podcasts.any((p) => p.followed));
    await ui.until('the offer to notify of it', () => find.widgetWithText(TextButton, 'Notify me').hitTestable().evaluate().isNotEmpty);

    await ui.click(find.descendant(of: find.byType(NavigationBar), matching: find.text(Section.settings.label)));
    appNavigation.openSettings(SettingsPane.account);
    await ui.until('the account', () => find.widgetWithText(TextButton, 'See plans').hitTestable().evaluate().isNotEmpty);
    expect(find.textContaining('Your free week is on until'), findsOneWidget);
    expect(find.text('Find a YouTube channel'), findsNothing);
  },
);
