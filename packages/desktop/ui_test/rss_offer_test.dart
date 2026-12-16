// On Local YouTube, which has no RSS feeds, a followed playlist still has
// the RSS pill, and Share a Get RSS feed row: both open a sheet that says
// what RSS 10 GB adds and costs, and goes on to the RSS plans.
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'rss-offer@example.com';
const _password = 'correct horse';
const _playlist = 'PLrssofferaaaaaaaa';

void main() => uiTest(
  'on Local YouTube the RSS pill and Share offer an RSS plan',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: 'arssoffer01', title: 'Two seconds')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    // Followed at one tap: Local YouTube has no RSS feed to choose.
    await ui.sidebar(Section.library.label);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the playlist', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final pill = find.byTooltip('Get RSS feed').hitTestable();
    await ui.until('the RSS pill', () => pill.evaluate().isNotEmpty);

    // The pill's sheet: what RSS 10 GB adds, and its price.
    await ui.click(pill);
    final plans = find.widgetWithText(FilledButton, 'See RSS plans').hitTestable();
    await ui.until('the offer', () => plans.evaluate().isNotEmpty);
    expect(find.text('You’re on Local YouTube'), findsOneWidget);
    expect(find.text('RSS 10 GB'), findsOneWidget);
    expect(find.textContaining(r'$5.99 a month or $59 a year'), findsOneWidget);
    await ui.click(plans);
    final bigger = find.textContaining('100 GB');
    await ui.until('the RSS plans', () => bigger.hitTestable().evaluate().isNotEmpty);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the plans gone', () => bigger.evaluate().isEmpty);

    // Share offers it too, in the same sheet.
    await ui.click(find.byWidgetPredicate((w) => w is GlassIcon && w.tooltip == 'Share').hitTestable());
    final get = find.text('Get RSS feed').hitTestable();
    await ui.until('Get RSS feed in Share', () => get.evaluate().isNotEmpty);
    await ui.click(get);
    await ui.until('the offer from Share', () => plans.evaluate().isNotEmpty);
    expect(ui.services.feeds.cloud, isEmpty);
  },
);
