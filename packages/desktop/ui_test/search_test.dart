// Search asks a source, Podcasts or YouTube, for the kind its chips say.
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/net.dart' as net;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/ui.dart' show EpisodeSheet;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('Search narrows Podcasts and YouTube to a kind, and opens on the last asked', (ui) async {
  const title = 'Searched for';
  final library = ui.services.library;
  final field = find.byType(TextField).hitTestable();
  Finder button(String label) => find.widgetWithText(TextButton, label).hitTestable();
  Finder row(String text) => find.widgetWithText(ResultRow, text).hitTestable();
  Future<void> type(String query) async {
    await ui.tester.enterText(field, query);
    await ui.tester.pump();
  }

  // Nothing typed, or a link: nothing to narrow.
  await ui.sidebar(Section.search.label);
  expect(button('Episodes'), findsNothing);
  await type('${ui.podcast.feed}');
  expect(button('Episodes'), findsNothing);

  await type(ui.podcast.search(title));
  await ui.until('the show', () => row(title).evaluate().isNotEmpty);
  expect(button('Follow'), findsOneWidget);

  // An episode plays from its row, and opens over its show.
  await ui.click(button('Episodes'));
  await ui.until('the episode', () => row(Podcasts.episode).evaluate().isNotEmpty);
  expect(find.textContaining('$title · '), findsOneWidget);
  await ui.click(find.byTooltip('Play').hitTestable());
  await ui.until('it playing', () => ui.services.player.playing);
  expect(ui.services.player.current?.podcastTitle, title);
  expect(library.podcasts, isEmpty, reason: 'playing follows nothing');
  await ui.until('its pause', () => find.byTooltip('Pause').hitTestable().evaluate().isNotEmpty);
  await ui.services.player.stop();
  await ui.click(row(Podcasts.episode));
  await ui.until('its sheet', () => find.byType(EpisodeSheet).evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.escape);
  expect(library.podcasts, isEmpty, reason: 'nor does opening');
  await ui.sidebar(Section.search.label);

  // One the feed no longer has opens its show, and says so.
  await type(ui.podcast.search(title, gone: true));
  await ui.until('the lost episode', () => row('Ten minutes lost').evaluate().isNotEmpty);
  await ui.click(row('Ten minutes lost'));
  await ui.until('what happened', () => find.text('Couldn’t find that episode in “$title”.').evaluate().isNotEmpty);
  expect(find.byType(EpisodeSheet), findsNothing);
  await ui.sidebar(Section.search.label);

  // Found nothing, it offers the other kind.
  await type('nobody knows');
  await ui.until('nothing', () => find.text('No episodes found for “nobody knows”.').evaluate().isNotEmpty);
  await ui.click(button('Search shows'));
  await ui.until('nothing either', () => find.text('No shows found for “nobody knows”.').evaluate().isNotEmpty);
  await ui.click(button('Episodes'));

  // YouTube is asked anew for each kind, and only for the one chosen.
  const everything = (id: 'eeeeeeeeeee', title: 'Everything on it', channel: 'Quiet Talks', length: '6:07');
  const video = (id: 'fffffffffff', title: 'Videos on it', channel: 'Quiet Talks', length: '1:02:03');
  await ui.youtube.search('search kinds', [everything]);
  await type('search kinds');
  await ui.click(button('YouTube'));
  await ui.until('everything', () => row(everything.title).evaluate().isNotEmpty);
  await ui.youtube.search('search kinds', [video]);
  await ui.click(button('Videos'));
  await ui.until('the videos', () => row(video.title).evaluate().isNotEmpty);
  expect(row(everything.title), findsNothing);
  await ui.click(button('All'));
  expect(row(everything.title), findsOneWidget, reason: 'kept, so not asked again');

  // A channel is all the mock doesn't have: nothing of it, and the way back.
  await ui.click(button('Channels'));
  await ui.until('no channels', () => find.text('No channels found on YouTube for “search kinds”.').evaluate().isNotEmpty);
  await ui.click(button('Show everything'));
  expect(row(everything.title), findsOneWidget);

  // Failed, it can be asked again.
  await ui.youtube.search('search kinds', null);
  await ui.click(button('Playlists'));
  await ui.until('the failure', () => find.text('Couldn’t search YouTube.').evaluate().isNotEmpty);
  await ui.youtube.search('search kinds', []);
  await ui.click(button('Try again'));
  await ui.until('no playlists', () => find.text('No playlists found on YouTube for “search kinds”.').evaluate().isNotEmpty);

  // Find keeps to the source last asked; one that names its own goes there.
  await ui.sidebar(Section.home.label);
  appNavigation.openSearch();
  await ui.until('YouTube still', () => button('Playlists').evaluate().isNotEmpty);
  expect(library.searchesYouTube && library.searchesEpisodes, isTrue, reason: 'both kept for the next launch');
  appNavigation.openSearch(youtube: false);
  await ui.until('Podcasts', () => button('Shows').evaluate().isNotEmpty);
  expect(library.searchesYouTube, isFalse);

  // When Apple's edge stalls without answering, search hedges through
  // Listenjar's fallback and finds shows and episodes anyway.
  final keptSilence = net.silence;
  net.silence = const Duration(milliseconds: 500);
  MediaNetwork.appleSilent = true;
  try {
    const stalled = 'Found through fallback';
    await ui.click(button('Shows'));
    await type(ui.podcast.search(stalled));
    await ui.until('the fallback show', () => row(stalled).evaluate().isNotEmpty);
    await ui.click(button('Episodes'));
    await ui.until('the fallback episode', () => row(Podcasts.episode).evaluate().isNotEmpty);
  } finally {
    MediaNetwork.appleSilent = false;
    net.silence = keptSilence;
    ui.services.directory.wake();
  }
});
