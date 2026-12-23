// A podcast's playlist that YouTube sorts by Popular lists newest first, as
// podcasts do: looked at, followed, and when a new episode comes out. One in
// its creator's order stays in it.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/ui.dart' show EpisodeRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'popular@example.com';
const _password = 'correct horse';
const _popular = 'PLpopularaaaaaaaa';
const _creators = 'PLpopularcreators';

Map<String, Object?> _video(String id, String title, String published, {bool hidden = false}) => {
  'id': id,
  'title': title,
  'published_at': '${published}T12:00:00Z',
  'lockup': true,
  'duration_seconds': 600,
  if (hidden) 'hidden': true,
};

final _hit = _video('popular0001', 'The hit', '2025-03-01');
final _second = _video('popular0002', 'The runner-up', '2026-02-01');
// YouTube leaves it out unless asked for unavailable videos too.
final _hidden = _video('popular0003', 'The hidden one', '2025-09-01', hidden: true);
final _oldest = _video('popular0004', 'The first ever', '2024-01-01');
final _latest = _video('popular0005', 'The latest', '2026-05-01');
final _new = _video('popular0006', 'Just out', '2026-06-01');

void main() => uiTest(
  'a playlist YouTube sorts by Popular lists newest first, and one in its creator’s order stays in it',
  before: (backend) async {
    const youtube = YouTube();
    await youtube.listing(_popular, [_hit, _second, _hidden], more: [[_oldest, _latest]], sort: 'Popular');
    await youtube.listing(_creators, [
      _video('popular0011', 'Part one', '2025-02-01'),
      _video('popular0012', 'Part two', '2025-01-01'),
      _video('popular0013', 'Part three', '2025-03-01'),
    ], sort: 'Creator provided');
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;
    final popular = parseYouTubeLink('https://www.youtube.com/playlist?list=$_popular')!;
    final creators = parseYouTubeLink('https://www.youtube.com/playlist?list=$_creators')!;
    // As the show's page lists them until the listener sorts it.
    List<String> listed(int show) => [for (final e in library.episodes(show, oldestFirst: library.podcast(show)!.inOrder)) e.title];
    double top(String title) => ui.tester.getTopLeft(find.widgetWithText(EpisodeRow, title)).dy;

    await ui.settings(SettingsPane.account);
    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, _email);
    await ui.tester.enterText(form.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => podcasts.paid() ?? false);

    // Looked at: newest first from the first videos it shows.
    final firsts = <String>{};
    void watch() {
      if (library.podcastBySource(popular.url) case final show?) firsts.addAll(listed(show.id).take(1));
    }

    library.addListener(watch);
    appNavigation.openYouTube(popular);
    await ui.until('every video', () => switch (library.podcastBySource(popular.url)) {
      final show? => listed(show.id).length == 5,
      null => false,
    });
    library.removeListener(watch);
    final show = library.podcastBySource(popular.url)!.id;
    const newestFirst = ['The latest', 'The runner-up', 'The hidden one', 'The hit', 'The first ever'];
    expect(listed(show), newestFirst);
    expect(firsts, {'The latest'}, reason: 'the hit never shows first, not even while the page loads');
    await ui.until('its rows', () => find.widgetWithText(EpisodeRow, 'The hit').evaluate().isNotEmpty);
    expect(top('The latest'), lessThan(top('The hit')));

    // Followed: the three newest are the ones to play.
    await podcasts.followYouTube(popular, CancellationToken());
    await ui.until('the first refresh', () => library.podcast(show)?.refreshedAt != null);
    expect(listed(show), newestFirst);
    expect([for (final e in library.episodes(show, oldestFirst: true)) if (!e.played) e.title], newestFirst.take(3));

    // A new episode is the least popular yet, and lists first.
    await const YouTube().listing(_popular, [_hit, _second, _hidden], more: [[_oldest, _latest, _new]], sort: 'Popular');
    await podcasts.refresh(library.podcast(show)!);
    expect(listed(show), ['Just out', ...newestFirst]);

    // The creator put these in order themselves.
    final parts = await podcasts.followYouTube(creators, CancellationToken());
    await ui.until('its parts', () => library.podcast(parts.id)?.refreshedAt != null);
    expect(listed(parts.id), ['Part one', 'Part two', 'Part three']);
  },
);
