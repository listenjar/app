// When the last episode finishes playing, Up Next and Now Playing empty instead
// of keeping the finished episode loaded. The same holds when the sleep timer
// ends at the end of an episode, and marking the playing episode played clears
// its saved position instead of restoring where playback paused.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying;
import 'package:desktop/player.dart' show SleepAtEnd;
import 'package:desktop/up_next.dart' show UpNextSliver;

import 'harness/harness.dart';
import 'harness/silent_player.dart';

void main() => uiTest('finishing the last episode empties Now Playing and Up Next', (ui) async {
  final (library, player) = (ui.services.library, ui.services.player);
  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Up Next End', episodes: 3), CancellationToken());
  final [first, second, third] = library.episodes(show.id);

  // Queue one episode after the one playing, open Up Next, and finish both.
  await player.playEpisode(first);
  await ui.until('first playing', () => player.current?.id == first.id && player.playing && !player.loading);
  library.playLast([second.id]);
  Finder inList(Finder finder) => find.descendant(of: find.byType(UpNextSliver), matching: finder);
  await ui.nowPlaying();
  await ui.click(find.descendant(of: find.byType(NowPlaying), matching: find.text('Up Next')));
  await ui.until('the second waiting', () => inList(find.text(second.title)).evaluate().isNotEmpty);

  // First ends -> second starts automatically, queue is now empty.
  await SilentSound.complete();
  await ui.until('second playing', () => player.current?.id == second.id && player.playing && !player.loading);
  expect(library.episode(first.id)!.played, isTrue);
  expect(library.episode(first.id)!.position, Duration.zero);
  await ui.until('nothing waiting', () => inList(find.textContaining('Nothing up next')).evaluate().isNotEmpty);

  // The last episode ends -> Now Playing closes, with nothing left to show.
  await SilentSound.complete();
  await ui.until('Now Playing cleared', () => player.current == null && library.nowPlaying == null);
  await ui.until('Now Playing closed', () => find.byType(NowPlaying).evaluate().isEmpty);
  await ui.tester.pumpAndSettle();
  expect(library.episode(second.id)!.played, isTrue);
  expect(library.episode(second.id)!.position, Duration.zero);
  expect(find.descendant(of: find.byType(MiniPlayer), matching: find.text(second.title)), findsNothing);

  // Sleep at end of episode clears Now Playing while keeping queued episodes waiting.
  await player.playEpisode(third);
  await ui.until('third playing', () => player.current?.id == third.id && player.playing && !player.loading);
  library.setPlayed([first.id], false);
  library.playLast([first.id]);
  player.setSleep(const SleepAtEnd());
  await SilentSound.complete();
  await ui.until('sleep stopped playback', () => player.current == null && library.nowPlaying == null && player.sleep == null);
  expect(library.episode(third.id)!.played, isTrue);
  expect(library.queue.map((e) => e.id), [first.id]);
  await ui.until('it waiting in the mini player', () => find.descendant(of: find.byType(MiniPlayer), matching: find.text('Up Next · 1')).evaluate().isNotEmpty);

  // Marking the currently playing episode played partway through keeps position at 0.
  await player.play();
  await ui.until('queued first playing', () => player.current?.id == first.id && player.playing && !player.loading);
  await player.seek(const Duration(minutes: 3));
  await player.markPlayedAndNext();
  await ui.until('marked played cleared', () => player.current == null && library.nowPlaying == null);
  expect(library.episode(first.id)!.played, isTrue);
  expect(library.episode(first.id)!.position, Duration.zero);
});
