// A channel followed in the Cloud goes in from its latest episodes on, not
// years back: the sync uploads those and leaves the older ones, until the
// listener asks for them from the show's More menu.
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sync.dart' show cloudLatest;
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'cloud-latest@example.com';
const _password = 'correct horse';
const _channel = (id: 'UCcloudlatestaaaaaaaaaaa', name: 'Daily Rooms');
const _older = 2;

/// One a day through March, newest first, as a channel lists them.
final _videos = [
  for (var day = cloudLatest + _older; day >= 1; day--)
    {
      'id': 'alatestvi${day.toString().padLeft(2, '0')}',
      'title': 'Day $day',
      'owner': {'id': _channel.id, 'name': _channel.name},
      'duration_seconds': 600,
      'published_at': '2026-03-${day.toString().padLeft(2, '0')}T12:00:00Z',
    },
];

void main() => uiTest(
  'a channel followed in the Cloud uploads its latest episodes, and the older ones when asked',
  before: (backend) async {
    const youtube = YouTube();
    final rest = _channel.id.substring(2);
    await youtube.listing('UULF$rest', _videos);
    await youtube.listing('UU$rest', _videos);
    await youtube.channel(_channel.id, handle: 'dailyrooms', name: _channel.name, tabs: ['videos']);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000);
  },
  (ui) async {
    final feeds = ui.services.feeds;
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    await ui.sidebar(Section.library.label);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/channel/${_channel.id}')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the channel', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow in Cloud');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    await ui.click(inCloud);

    // Its latest episodes, and a start in the Cloud there.
    int? live() => feeds.cloud.firstOrNull?.episodeCount;
    void sound() {
      final feed = feeds.cloud.firstOrNull;
      final status = feed == null ? null : feeds.statusOf(feed);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
    }

    await ui.until('its latest episodes', () {
      sound();
      return live() == cloudLatest && feeds.cloud.single.startsAfter != null;
    });
    expect(feeds.cloud.single.waitingCount, 0);

    // The older ones, asked for from More.
    await ui.click(find.descendant(of: find.byType(GlassIcon), matching: find.byTooltip('More')).hitTestable());
    final older = find.widgetWithText(MenuItemButton, 'Add older episodes');
    await ui.until('the menu', () => older.evaluate().isNotEmpty);
    await ui.click(older);
    final sure = find.widgetWithText(TextButton, 'Add older episodes');
    await ui.until('the question', () => sure.evaluate().isNotEmpty);
    await ui.click(sure);
    await ui.until('the older episodes', () {
      sound();
      return live() == cloudLatest + _older;
    });
    expect(feeds.cloud.single.startsAfter, isNull);
  },
);
