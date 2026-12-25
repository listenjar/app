// A playlist's RSS feed that keeps only its latest episodes goes by when they
// came out, whatever order the playlist is in: here a series, which adds each
// new one at its end. It asks before any leave, also when this device hasn't
// heard of the latest ones yet, uploaded from another. Back at All that fit, it
// has all of it again.
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'keep-playlist@example.com';
const _password = 'correct horse';
const _playlist = 'PLkeepplaylistaaaa';

/// The day the series began: recent enough for its listing to tell its days
/// apart.
final _began = DateTime.now().toUtc().subtract(const Duration(days: 12));

String _id(int part) => 'akeepplay${part.toString().padLeft(2, '0')}';
String _out(int part) => _began.add(Duration(days: part)).toIso8601String();

/// The series once it had [parts], one a day, the first on top.
Future<void> _publish(int parts) => const YouTube().listing(_playlist, title: 'A series', [
  for (var part = 1; part <= parts; part++)
    {
      'id': _id(part),
      'title': 'Part $part',
      'duration_seconds': 600,
      'published_at': _out(part),
      'uploaded_at': _out(part).substring(0, 10),
    },
]);

void main() => uiTest(
  'a playlist’s RSS feed keeps the episodes that came out last',
  before: (backend) async {
    await _publish(5);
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
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the playlist', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    await ui.click(inCloud);

    /// Waits for the listener to hold the parts from [first] to [last], and no
    /// others, uploaded.
    Future<void> holds(String what, int first, int last) async {
      final parts = {for (var part = first; part <= last; part++) 'Part $part'};
      await ui.heard(
        what,
        () async {
          final feed = feeds.cloud.single;
          if (feeds.statusOf(feed) case final status? when status.failed > 0) fail('The sync failed: ${status.error}');
          return {
            for (final e in await feeds.episodes(feed))
              if (e.uploadedAt != null) e.title,
          };
        },
        (now) => now.length == parts.length && now.containsAll(parts),
      );
    }

    Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();
    Future<void> pick(String latest) async {
      await ui.click(button('Keep'));
      await ui.until('the choices', () => find.text('Episodes to keep').evaluate().isNotEmpty);
      await ui.click(button(latest));
    }

    await ui.until('its RSS feed', () => feeds.cloud.isNotEmpty);
    await holds('all of the playlist', 1, 5);

    // Once this device has nothing left to hear of, two more come out, and
    // another of the listener's uploads them.
    await feeds.sync();
    await feeds.ask!();
    await _publish(7);
    final other = await ui.backend.device(email: _email, password: _password);
    for (final part in [6, 7]) {
      final url = youTubeVideoUrl(_id(part));
      await ui.backend.land(url, Uint8List.fromList('part $part'.codeUnits));
      await other.upload(feeds.cloud.single.id, NewEpisode(sourceUrl: url, title: 'Part $part', publishedAt: _out(part)));
    }
    await holds('the two from the other device', 1, 7);
    expect(feeds.cloud.single.episodeCount, 5, reason: 'this device hasn’t heard of them');

    await ui.click(find.byTooltip('RSS feed').hitTestable());
    await ui.until('the RSS feed sheet', () => button('Keep').evaluate().isNotEmpty);
    await pick('Latest 5');
    await ui.until('the question', () => find.textContaining('2 older episodes leave your storage now').evaluate().isNotEmpty);
    await ui.click(find.widgetWithText(FilledButton, 'Keep latest 5').hitTestable());
    await holds('the last five out', 3, 7);

    await _publish(8);
    feeds.syncNow();
    await holds('the new one in the oldest one’s place', 4, 8);

    await pick('All that fit');
    await holds('all of the playlist again', 1, 8);
    expect(feeds.cloud.single.keep, isNull);
    expect(feeds.cloud.single.waitingCount, 0);
  },
);
