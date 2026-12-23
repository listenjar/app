// Jumping forward and back says how far on the seek bar, wherever the listener
// sees one: the jumps they make in a row add up, back ones taken off, and once
// they rest it's gone and the next jump counts anew.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/jump_pill.dart' show JumpPill;
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying, Scrubber;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('jumps add up on the seek bar in the mini player, Now Playing and full screen', (ui) async {
  final (tester, player) = (ui.tester, ui.services.player);
  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Jumped around', video: true), CancellationToken());
  await player.playEpisode(ui.services.library.episodes(show.id).single);
  await ui.until('it playing', () => player.playing && !player.loading);
  final length = player.duration!;

  Finder anyPill() => find.descendant(of: find.byType(JumpPill), matching: find.byType(Text));
  Future<void> says(String far) => ui.until('“$far”', () => find.descendant(of: find.byType(JumpPill), matching: find.text(far)).evaluate().isNotEmpty);
  Future<void> rests() => ui.until('the bar as it was', () => anyPill().evaluate().isEmpty);
  // In a row, as fast as they come: no frame between them.
  Future<void> press(List<LogicalKeyboardKey> keys) async {
    for (final key in keys) {
      await tester.sendKeyEvent(key);
    }
  }

  const back = LogicalKeyboardKey.arrowLeft;
  const forward = LogicalKeyboardKey.arrowRight;

  // The mini player's own buttons, on a computer.
  Finder button(String tip) => find.descendant(of: find.byType(MiniPlayer), matching: find.byTooltip(tip));
  await player.seek(const Duration(minutes: 5));
  await tester.tap(button('Forward 30 seconds'));
  await tester.tap(button('Forward 30 seconds'));
  await tester.tap(button('Back 15 seconds'));
  await says('+45');
  expect(player.position, const Duration(minutes: 5, seconds: 45));
  final bar = tester.getRect(find.byType(MiniPlayer));
  final onLine = tester.getRect(find.byType(JumpPill)).bottom;
  expect(onLine, lessThanOrEqualTo(bar.bottom), reason: 'nothing cuts it off');
  for (final tip in ['Back 15 seconds', 'Forward 30 seconds']) {
    expect(tester.getRect(anyPill()).overlaps(tester.getRect(button(tip))), isFalse, reason: 'it leaves “$tip” clear');
  }
  await rests();
  await tester.tap(button('Back 15 seconds'));
  await says('−15');

  // Now Playing, by its keys; over a minute, and no further than the start.
  await ui.nowPlaying();
  await rests();
  await press([forward, forward, forward]);
  await says('+1:30');
  expect(player.position, const Duration(minutes: 7), reason: 'each starts where the last one goes');
  final track = tester.getRect(find.byType(Slider).hitTestable()).deflate(7);
  expect(
    tester.getCenter(anyPill()).dx,
    moreOrLessEquals(track.left + track.width * (player.position.inSeconds / length.inSeconds), epsilon: 1),
    reason: 'where the bar has got to',
  );
  await player.seek(const Duration(seconds: 10));
  await rests();
  await press([back, back]);
  await says('−10');
  expect(player.position, Duration.zero);

  // Full screen: with the controls away, the bar alone comes up, where it is
  // among them.
  await ui.press(LogicalKeyboardKey.keyF);
  await ui.until('full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isEmpty);
  final leave = find.byTooltip('Leave full screen (F)').hitTestable();
  final among = tester.getRect(find.byType(Scrubber).hitTestable());
  await ui.until('the controls gone', () => leave.evaluate().isEmpty);
  await press([forward]);
  await says('+30');
  expect(leave, findsNothing);
  expect(tester.getRect(find.byType(Scrubber)), among);
  await ui.until('the bar gone', () => find.byType(Scrubber).evaluate().isEmpty);

  // Not loaded yet, as when the app opens again: from where it will start,
  // wherever the sound was.
  await player.stop();
  await ui.until('full screen and Now Playing closed', () => find.byType(NowPlaying, skipOffstage: false).evaluate().isEmpty);
  await player.playEpisode(ui.services.library.episodes(show.id).single, start: false, startAt: const Duration(minutes: 2));
  await ui.until('the mini player', () => button('Forward 30 seconds').hitTestable().evaluate().isNotEmpty);
  expect(player.prepared, isFalse);
  await tester.tap(button('Forward 30 seconds'));
  await says('+30');
  expect(player.position, const Duration(minutes: 2, seconds: 30));
});
