// A channel followed in the Cloud goes in from its latest episodes on, not
// years back: the sync uploads those and leaves the older ones, until the
// listener asks for them from the show's Cloud menu. One cut off on its way up
// comes with the next sync, though YouTube only says it's hours old.
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sync.dart' show cloudLatest;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/sign_in.dart';

const _email = 'cloud-latest@example.com';
const _password = 'correct horse';
const _channel = (id: 'UCcloudlatestaaaaaaaaaaa', name: 'Daily Rooms');
const _older = 2;

/// Newest first, as a channel lists them: the latest a minute apart, all of them
/// `2h ago`, and the older ones from March.
final _videos = [
  for (var n = cloudLatest + _older; n >= 1; n--)
    {
      'id': 'alatestvi${n.toString().padLeft(2, '0')}',
      'title': 'Episode $n',
      'owner': {'id': _channel.id, 'name': _channel.name},
      'duration_seconds': 600,
      'published_at': _out(n),
      'uploaded_at': _out(n),
    },
];
final _hoursOld = DateTime.now().toUtc().subtract(const Duration(hours: 2, minutes: 5));

String _out(int n) =>
  n > _older ? _hoursOld.subtract(Duration(minutes: cloudLatest + _older - n)).toIso8601String() : '2026-03-0${n}T12:00:00Z';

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
    await ui.signIn(_email, _password);
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    await ui.sidebar(Section.library.label);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/channel/${_channel.id}')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the channel', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    MediaNetwork.silentUploads = 1;
    await ui.click(inCloud);

    // Its latest episodes, and a start in the Cloud there.
    int? live() => feeds.cloud.firstOrNull?.episodeCount;
    void sound() {
      final feed = feeds.cloud.firstOrNull;
      final status = feed == null ? null : feeds.statusOf(feed);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
    }

    await ui.until('its latest episodes but one', () {
      sound();
      return live() == cloudLatest - 1 && feeds.cloud.single.startsAfter != null;
    });
    feeds.stop();
    await ui.until('the sync to stop', () => !feeds.syncing);
    feeds.syncNow();
    await ui.until('its latest episodes', () {
      sound();
      return live() == cloudLatest;
    });
    await ui.until('the sync to end', () => !feeds.syncing);
    expect(live(), cloudLatest);
    expect(feeds.cloud.single.waitingCount, 0);

    // The older ones, asked for from the RSS pill's sheet.
    await ui.click(find.byTooltip('RSS feed').hitTestable());
    final older = find.widgetWithText(TextButton, 'Add older episodes').hitTestable();
    await ui.until('the RSS feed sheet', () => older.evaluate().isNotEmpty);
    await ui.click(older);
    final sure = find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Add older episodes'));
    await ui.until('the question', () => sure.evaluate().isNotEmpty);
    await ui.click(sure);
    await ui.until('the older episodes', () {
      sound();
      return live() == cloudLatest + _older;
    });
    expect(feeds.cloud.single.startsAfter, isNull);
  },
);
