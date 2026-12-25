// A channel's RSS feed that keeps only its latest episodes, as chosen in its
// sheet: the older ones leave the listener's storage once they're sure, a new
// one takes the oldest one's place, a bigger number brings older ones back up
// from this device, the next older one for one YouTube no longer plays, and All
// that fit offers the older ones again. Its link stays the same throughout.
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sync.dart' show cloudLatest;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'keep-latest@example.com';
const _password = 'correct horse';
const _channel = (id: 'UCkeeplatestaaaaaaaaaaaa', name: 'Late Rooms');

String _id(int day) => 'akeeplate${day.toString().padLeft(2, '0')}';
String _date(int day) => '2026-03-${day.toString().padLeft(2, '0')}';

/// The channel once it put out a video a day for [days], newest first; the
/// [gone] day's plays no more.
Future<void> _publish(int days, {int? gone}) async {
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
        'playback_unavailable': day == gone,
      },
  ];
  final rest = _channel.id.substring(2);
  await youtube.listing('UULF$rest', videos);
  await youtube.listing('UU$rest', videos);
}

void main() => uiTest(
  'a channel’s RSS feed keeps the latest episodes the listener asks for',
  before: (backend) async {
    await _publish(12);
    await const YouTube().channel(_channel.id, handle: 'laterooms', name: _channel.name, tabs: ['videos']);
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
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    await ui.click(inCloud);

    /// The days uploaded and the listener's, newest first.
    Future<List<String>> held() async {
      final feed = feeds.cloud.single;
      if (feeds.statusOf(feed) case final status? when status.failed > 0) fail('The sync failed: ${status.error}');
      return [
        for (final e in await feeds.episodes(feed))
          if (e.uploadedAt != null) e.title,
      ];
    }

    Future<void> holds(String what, int newest, int oldest, {int? without}) async {
      final days = [for (var day = newest; day >= oldest; day--) if (day != without) 'Day $day'];
      await ui.heard(what, held, (now) => now.join() == days.join());
    }

    await ui.until('its RSS feed', () => feeds.cloud.isNotEmpty);
    await holds('its latest episodes', 12, 12 - cloudLatest + 1);
    await ui.until('its link', () => feeds.cloud.single.rssUrl != null);
    final link = feeds.cloud.single.rssUrl;

    Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();
    Finder answer(String label) => find.widgetWithText(FilledButton, label).hitTestable();
    Future<void> pick(String latest) async {
      await ui.click(button('Keep'));
      await ui.until('the choices', () => find.text('Episodes to keep').evaluate().isNotEmpty);
      await ui.click(button(latest));
    }

    // Five of its ten would leave now, so it asks; Cancel leaves them all.
    await ui.click(find.byTooltip('RSS feed').hitTestable());
    await ui.until('the RSS feed sheet', () => button('Keep').evaluate().isNotEmpty);
    expect(find.text('All that fit'), findsOneWidget);
    await pick('Latest 5');
    await ui.until('the question', () => find.textContaining('5 older episodes leave your storage now').evaluate().isNotEmpty);
    await ui.click(answer('Cancel'));
    expect(feeds.cloud.single.keep, isNull);
    await ui.click(button('Latest 5'));
    await ui.until('the question again', () => answer('Keep latest 5').evaluate().isNotEmpty);
    await ui.click(answer('Keep latest 5'));
    await ui.until('the choice made', () => find.text('Episodes to keep').evaluate().isEmpty);
    expect(find.text('Latest 5'), findsOneWidget);
    expect(find.text('Add older episodes'), findsNothing);
    await holds('only the latest five', 12, 8);
    expect(await ui.backend.audio(youTubeVideoUrl(_id(8))), isNotNull);
    expect(await ui.backend.audio(youTubeVideoUrl(_id(7))), isNull, reason: 'nobody holds the one that left');

    // The next day's takes the oldest one's place.
    await _publish(13, gone: 4);
    feeds.syncNow();
    await holds('the new episode in the oldest one’s place', 13, 9);

    // More of them come up from here again, with nothing to ask.
    await pick('Latest 10');
    await ui.until('the bigger number', () => feeds.cloud.single.keep == 10);
    await holds('the older ones back', 13, 5);
    // One of its latest ten doesn't play: the one before it makes up the ten.
    feeds.syncNow();
    await holds('ten of them', 13, 3, without: 4);

    // All that fit: they stay, and the older ones are offered again.
    await pick('All that fit');
    await ui.until('no number', () => feeds.cloud.single.keep == null);
    await ui.until('the older ones offered', () => button('Add older episodes').evaluate().isNotEmpty);
    await holds('what it had', 13, 3, without: 4);
    expect(feeds.cloud.single.rssUrl, link);
  },
);
