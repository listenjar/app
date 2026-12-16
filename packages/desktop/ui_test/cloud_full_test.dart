// A channel in a full Cloud keeps getting episodes: when a new one has no
// room, the oldest leaves for it, and the show starts in the Cloud after the
// one that left. Nothing waits, and nothing asks the listener to make room.
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'cloud-full@example.com';
const _password = 'correct horse';
const _channel = (id: 'UCcloudfullaaaaaaaaaaaaa', name: 'Small Rooms');

/// Room for the audio of one of the YouTube mock's videos, not two.
const _limit = 60000;

String _id(int day) => 'acloudful${day.toString().padLeft(2, '0')}';
String _date(int day) => '2026-03-${day.toString().padLeft(2, '0')}';

/// The channel once it put out a video a day for [days], newest first.
Future<void> _publish(int days) async {
  const youtube = YouTube();
  final videos = [
    for (var day = days; day >= 1; day--)
      {
        'id': _id(day),
        'title': 'Day $day',
        'owner': {'id': _channel.id, 'name': _channel.name},
        'duration_seconds': 600,
        'published_at': '${_date(day)}T12:00:00Z',
        'uploaded_at': _date(day),
      },
  ];
  final rest = _channel.id.substring(2);
  await youtube.listing('UULF$rest', videos);
  await youtube.listing('UU$rest', videos);
}

void main() => uiTest(
  'with the Cloud full a channel’s oldest episode leaves for a newer one',
  before: (backend) async {
    await _publish(1);
    await const YouTube().channel(_channel.id, handle: 'smallrooms', name: _channel.name, tabs: ['videos']);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: _limit);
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
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    await ui.click(inCloud);

    Feed? show() => feeds.cloud.firstOrNull;
    void sound() {
      final status = switch (show()) {
        final feed? => feeds.statusOf(feed),
        null => null,
      };
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
    }

    // Its one video fills the Cloud.
    await ui.until('the first upload', () {
      sound();
      return show()?.episodeCount == 1;
    });
    final size = (await ui.backend.audio(youTubeVideoUrl(_id(1))))!.length;
    expect(size <= _limit && 2 * size > _limit, isTrue, reason: 'the YouTube mock’s audio, $size bytes, fits $_limit bytes once');
    expect(show()!.startsAfter, isNull);

    // The next day's has no room, so the first leaves for it: the show is in
    // the Cloud from after the first, with nothing waiting.
    await _publish(2);
    feeds.syncNow();
    await ui.until('the newer episode in the older one’s place', () {
      sound();
      return show()?.startsAfter != null && show()?.episodeCount == 1 && show()?.waitingCount == 0;
    });
    expect(await ui.backend.audio(youTubeVideoUrl(_id(2))), isNotNull);
    expect(await ui.backend.audio(youTubeVideoUrl(_id(1))), isNull, reason: 'nobody holds the one that left');
    final [newer, older] = await feeds.episodes(show()!);
    expect((newer.title, newer.uploadedAt != null, newer.beforeStart ?? false), ('Day 2', true, false));
    expect((older.title, older.uploadedAt != null, older.beforeStart ?? false), ('Day 1', false, true));
    expect(DateTime.parse(older.publishedAt), DateTime.utc(2026, 3));
    expect(DateTime.parse(show()!.startsAfter!), DateTime.parse(older.publishedAt), reason: 'it starts after the one that left');

    // Nothing is full: the Library doesn't ask to make room.
    expect(feeds.storageFull, isFalse);
    await ui.sidebar(Section.library.label);
    await ui.until('the Library', () => find.text(_channel.name).evaluate().isNotEmpty);
    expect(find.widgetWithText(TextButton, 'Make room'), findsNothing);
    expect(find.text('Storage full'), findsNothing);
  },
);
