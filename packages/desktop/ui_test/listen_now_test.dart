// Listen Now is the library's: nothing played once from search, nor a show
// only looked at, is there. A video is, where it was left, once it goes to a
// podcast of the listener's own. Continue listening has a card for each show
// the listener is in the middle of: a half-heard episode for two weeks, and a
// series, gone through in order, with its next part for as long as there is
// one, which plays on wherever the last part was started. New episodes are
// those out since the listener followed their show or in the two weeks before,
// each there until it's played to its end or marked as played, however old it
// gets, with how far the listener is in it.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/home_page.dart' show HomePage;
import 'package:desktop/library.dart' show ContinueCard, Library, PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/ui.dart' show EpisodeRow;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _email = 'listen-now@example.com';
const _password = 'correct horse';
const _video = (id: 'alistennow1', title: 'Looked up once');
const _series = 'PLlistennowseries';
const _parts = [
  (id: 'listennowp1', title: 'Lecture 1: Where it starts'),
  (id: 'listennowp2', title: 'Lecture 2: What comes next'),
  (id: 'listennowp3', title: 'Lecture 3: How it ends'),
];

void main() => uiTest(
  'Listen Now has what is in the library, and nothing only looked at or played once',
  before: (backend) async {
    await const YouTube().playlist('PLlistennowaaaaaa', const [_video]);
    await const YouTube().playlist(_series, _parts);
    // Nothing of Listenjar RSS's: what they make stays on this device.
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final (library, player, podcasts) = (ui.services.library, ui.services.player, ui.services.podcasts);
    final field = find.byType(TextField).hitTestable();

    Finder onListenNow(String text) => find.descendant(of: find.byType(HomePage), matching: find.textContaining(text));
    List<(String, String)> cards() => [for (final c in library.continueListening()) (c.show.title, c.episode.title)];

    /// Moves every episode's dates [by] into the past, as if that long
    /// went by. Signed in, the Cloud keeps the newest place of each, so it
    /// would give back the places this moves.
    void passes(Duration by, {String column = 'played_at'}) {
      library.database.execute('update episodes set $column = $column - ? where $column is not null', [by.inMilliseconds]);
      library.reload();
    }

    /// Plays [episode] and leaves it there.
    Future<void> leaveAt(PodcastEpisode episode, Duration place) async {
      await player.playEpisode(episode);
      await ui.until('it playing', () => player.current?.id == episode.id && player.playing && !player.loading);
      await player.seek(place);
      await player.stop();
    }

    final followed = await podcasts.follow(ui.podcast.feed, CancellationToken());
    final looked = await podcasts.open(ui.podcast.feedOf('Looked at'), CancellationToken());
    final heard = library.episodes(followed.id).single;

    // An episode out yesterday is new. Its feed doesn't say how long it is:
    // that's known once it loads.
    library.database.execute('update episodes set duration_ms = null, published_at = ?', [DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch]);
    library.reload();
    await ui.sidebar(Section.home.label);
    await ui.until('what’s new', () => onListenNow(Podcasts.show).evaluate().isNotEmpty);
    expect(onListenNow('Looked at'), findsNothing, reason: 'nothing of it is news to them');

    // Started, it stays, and says how far they are as it plays, as its card
    // does.
    final row = find.descendant(of: find.byType(HomePage), matching: find.byType(EpisodeRow));
    final progress = find.descendant(of: row, matching: find.byType(LinearProgressIndicator));
    double? heardOf() => progress.evaluate().isEmpty ? null : (progress.evaluate().single.widget as LinearProgressIndicator).value;
    Finder inRow(String text) => find.descendant(of: row, matching: find.textContaining(text));
    expect(heardOf(), isNull);
    await player.playEpisode(heard);
    await ui.until('it playing', () => player.current?.id == heard.id && player.playing && !player.loading);
    await player.seek(const Duration(minutes: 3));
    await ui.until('three minutes of it heard', () => heardOf() == 0.3 && inRow('7 min left').evaluate().isNotEmpty);
    await player.seek(const Duration(minutes: 5));
    await ui.until('half of it heard', () => heardOf() == 0.5 && inRow('5 min left').evaluate().isNotEmpty);
    expect(onListenNow('5 min left'), findsNWidgets(2), reason: 'its card and its row agree');
    await player.stop();
    await ui.tester.pump();
    expect(heardOf(), 0.5, reason: 'half heard, it’s still new');

    // Marked as played, it goes; unplayed again, it's back; played to its
    // end, it goes.
    await ui.click(find.descendant(of: row, matching: find.byTooltip('More')));
    await ui.click(find.widgetWithText(MenuItemButton, 'Mark as played').hitTestable());
    await ui.until('nothing new', () => row.evaluate().isEmpty && onListenNow('You’re all caught up.').evaluate().isNotEmpty);
    library.setPlayed([heard.id], false);
    await ui.until('it new again', () => row.evaluate().isNotEmpty && heardOf() == null);
    await player.playEpisode(library.episode(heard.id)!);
    await ui.until('it playing', () => player.current?.id == heard.id && player.playing && !player.loading);
    expect(row, findsOneWidget);
    await SilentSound.complete();
    await ui.until('it heard', () => library.episode(heard.id)!.played && row.evaluate().isEmpty);
    library.setPlayed([heard.id], false);

    // Months on it's still there. What was out over two weeks before they
    // followed its show isn't new.
    const months = Duration(days: 90);
    library.database.execute('update podcasts set subscribed_at = subscribed_at - ? where followed = 1', [months.inMilliseconds]);
    passes(months, column: 'published_at');
    await ui.until('it months old', () => library.episode(heard.id)!.publishedAt!.isBefore(DateTime.now().subtract(months)) && row.evaluate().isNotEmpty);
    passes(Library.newBefore, column: 'published_at');
    await ui.until('nothing new', () => onListenNow('You’re all caught up.').evaluate().isNotEmpty);

    await leaveAt(heard, const Duration(minutes: 1));
    await leaveAt(library.episodes(looked.id).single, const Duration(minutes: 2));
    await ui.until('where they left off', () => find.text('Continue listening').evaluate().isNotEmpty);
    expect(cards(), [(Podcasts.show, Podcasts.episode)]);
    expect(onListenNow('Looked at'), findsNothing);

    // Two weeks on, what they only half heard has gone, and keeps its place.
    passes(Library.continueFor + const Duration(hours: 1));
    await ui.until('no cards', () => find.text('Continue listening').evaluate().isEmpty);
    expect(cards(), isEmpty);
    expect(library.episode(heard.id)!.position, const Duration(minutes: 1));

    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the account', () => ui.services.account.user != null);

    // Played again, it's back.
    final own = library.createOwn('Talks');
    await leaveAt(library.episode(heard.id)!, const Duration(minutes: 2));

    final play = find.byTooltip('Play').hitTestable();
    await ui.sidebar(Section.search.label);
    await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=${_video.id}');
    await ui.until('the video', () => play.evaluate().isNotEmpty);
    await ui.click(play);
    await ui.until('the video playing', () => player.current?.youtubeId == _video.id && player.playing && !player.loading);
    await player.seek(const Duration(minutes: 3));
    final video = player.current!;
    await player.stop();

    await ui.sidebar(Section.home.label);
    await ui.until('where they left off', () => find.text('Continue listening').evaluate().isNotEmpty);
    expect(cards(), [(Podcasts.show, Podcasts.episode)]);
    expect(onListenNow(Podcasts.show), findsOneWidget);
    expect(onListenNow('Looked at'), findsNothing);
    expect(onListenNow(_video.title), findsNothing);

    // Played on, and added while it plays.
    await player.playEpisode(library.youtubeVideo(_video.id)!);
    await ui.until('the video playing', () => player.playing && !player.loading);
    expect(player.position, const Duration(minutes: 3));
    await ui.sidebar(Section.search.label);
    final found = find.byType(ResultRow).hitTestable();
    await ui.until('the video', () => found.evaluate().isNotEmpty);
    await ui.hold(found.first);
    await ui.click(find.widgetWithText(MenuItemButton, own.title));
    await ui.until('it added', () => library.episodes(own.id).isNotEmpty);
    expect(player.playing, isTrue, reason: 'it plays on');
    expect((player.current?.id, player.current?.podcastTitle), (video.id, own.title));
    expect(player.mediaItem.value?.album, own.title);
    await player.seek(const Duration(minutes: 4));
    await player.stop();

    await ui.sidebar(Section.home.label);
    await ui.until('the video', () => onListenNow(_video.title).evaluate().isNotEmpty);
    expect(cards(), [(own.title, _video.title), (Podcasts.show, Podcasts.episode)]);
    expect([for (final c in library.continueListening()) c.episode.position], [const Duration(minutes: 4), const Duration(minutes: 2)]);
    expect(library.episodes(own.id), hasLength(1));
    expect(onListenNow('Looked at'), findsNothing);

    // A series: a part ends, started anywhere, and the next one plays.
    final series = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_series')!, CancellationToken());
    await ui.until('its parts', () => library.episodes(series.id).length == _parts.length);
    expect(library.podcast(series.id)!.inOrder, isTrue);
    final [first, second, third] = library.episodes(series.id, oldestFirst: true);
    expect([first.title, second.title, third.title], [for (final p in _parts) p.title]);
    await player.playEpisode(first);
    await ui.until('the first part playing', () => player.current?.id == first.id && player.playing && !player.loading);
    await SilentSound.complete();
    await ui.until('the second part playing', () => player.current?.id == second.id && player.playing && !player.loading);
    expect(library.episode(first.id)!.played, isTrue);
    await player.seek(const Duration(minutes: 2));
    await player.stop();
    await ui.until('its card', () => onListenNow(second.title).evaluate().isNotEmpty);
    // Other shows' places come back from the Cloud as it likes: only the
    // series' own card counts from here.
    final title = library.podcast(series.id)!.title;
    ContinueCard? card() => library.continueListening().where((c) => c.show.id == series.id).firstOrNull;
    expect((card()?.episode.title, card()?.part), (second.title, (2, 3)));
    expect(onListenNow('2 of 3'), findsOneWidget);
    expect(onListenNow(title), findsWidgets);

    // Weeks on, a series they're going through stays.
    passes(Library.continueFor * 4);
    expect(card()?.episode.title, second.title);

    // Its part done, the card moves on to the next.
    library.setPlayed([second.id], true);
    await ui.until('the next part', () => onListenNow('3 of 3').evaluate().isNotEmpty);
    expect(card()?.episode.title, third.title);

    // Removed, it's gone until they play it again.
    final more = find.descendant(
      of: find.ancestor(of: onListenNow(third.title).first, matching: find.byType(InkWell)).first,
      matching: find.byTooltip('More'),
    );
    await ui.click(more.hitTestable().first);
    final remove = find.widgetWithText(MenuItemButton, 'Remove from Continue listening').hitTestable();
    await ui.until('the menu', () => remove.evaluate().isNotEmpty);
    await ui.click(remove);
    await ui.until('its card gone', () => card() == null && onListenNow('3 of 3').evaluate().isEmpty);
    expect(library.episode(third.id)!.played, isFalse, reason: 'removing it marks nothing played');
    await leaveAt(third, const Duration(minutes: 1));
    await ui.until('its card again', () => onListenNow('3 of 3').evaluate().isNotEmpty);
    expect(card()?.episode.title, third.title);

    // Its last part done, the series has no card.
    library.setPlayed([third.id], true);
    await ui.until('its card gone', () => onListenNow('3 of 3').evaluate().isEmpty);
    expect(card(), isNull);
  },
);
