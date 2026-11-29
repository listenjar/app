// Space plays and pauses wherever the listener is in the window, except
// while they type.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/shell.dart' show Section;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/podcast_host.dart';

void main() => uiTest('space plays and pauses wherever the listener is in the window', (ui) async {
  final player = ui.services.player;
  final show = await ui.services.podcasts.follow(ui.podcast.feed, CancellationToken());
  await player.playEpisode(ui.services.library.episodes(show.id).single);
  await ui.until('the episode playing', () => player.playing && !player.loading);

  /// Space twice: pauses, then plays.
  Future<void> toggles(String where) async {
    await ui.press(LogicalKeyboardKey.space);
    expect(player.playing, isFalse, reason: 'space pauses $where');
    await ui.press(LogicalKeyboardKey.space);
    expect(player.playing, isTrue, reason: 'space plays $where');
  }

  await toggles('at the start');

  for (final section in [...Section.values, Section.home]) {
    await ui.sidebar(section.label);
    await toggles('in ${section.label}');
  }

  await ui.sidebar(PodcastHost.show);
  await toggles('on a show the sidebar opened');
  await ui.sidebar(Section.library.label);
  await toggles('back in Library from a show the sidebar opened');

  await ui.sidebar(Section.search.label);
  await ui.click(find.byType(TextField).hitTestable());
  await ui.press(LogicalKeyboardKey.space);
  expect(player.playing, isTrue, reason: 'space types in a text field');
  await ui.sidebar(Section.queue.label);
  await toggles('in Up Next, having typed in Search');

  await ui.click(find.byTooltip('Now Playing'));
  expect(find.byType(NowPlaying), findsOneWidget);
  await toggles('in Now Playing');
  await ui.press(LogicalKeyboardKey.escape);
  await ui.until('Now Playing to close', () => find.byType(NowPlaying).evaluate().isEmpty);
  await toggles('with Now Playing closed');
});
