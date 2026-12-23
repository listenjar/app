// The digits go to tenths of the episode, as on YouTube, in Now Playing and
// full screen: on both rows of keys, playing or paused, and nowhere else.
// They go as a click on the seek bar does: only skips say how far.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/jump_pill.dart' show JumpPill;
import 'package:desktop/keys.dart' show listenerTypes;
import 'package:desktop/now_playing.dart' show NowPlaying, Scrubber;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('0 to 9 go to tenths of the episode in Now Playing and full screen', (ui) async {
  final player = ui.services.player;
  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('In tenths', video: true, transcript: true), CancellationToken());
  await player.playEpisode(ui.services.library.episodes(show.id).single);
  await ui.until('it playing', () => player.playing && !player.loading);
  final length = player.duration!;

  final pill = find.descendant(of: find.byType(JumpPill), matching: find.byType(Text));
  Future<void> goes(LogicalKeyboardKey key, int percent) async {
    await ui.press(key);
    expect(player.position, length * percent ~/ 100, reason: '${key.keyLabel} goes to $percent%');
    expect(pill, findsNothing, reason: '${key.keyLabel} says where, not how far');
  }

  const digits = [
    LogicalKeyboardKey.digit0,
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
    LogicalKeyboardKey.digit8,
    LogicalKeyboardKey.digit9,
  ];

  // With Now Playing closed they do nothing.
  final start = player.position;
  await ui.press(LogicalKeyboardKey.digit5);
  expect(player.position, start, reason: 'only Now Playing and full screen take digits');

  await ui.nowPlaying();
  for (final (i, digit) in digits.indexed.toList().reversed) {
    await goes(digit, i * 10);
  }
  await goes(LogicalKeyboardKey.numpad9, 90);
  await goes(LogicalKeyboardKey.numpad0, 0);
  expect(player.playing, isTrue);

  // Paused, it stays paused where it goes.
  await player.pause();
  await goes(LogicalKeyboardKey.digit4, 40);
  expect(player.playing, isFalse);
  await player.play();

  // In a text field they're typed.
  final page = find.byType(NowPlaying);
  final tab = find.descendant(of: page, matching: find.text('Transcript')).hitTestable();
  final search = find.descendant(of: page, matching: find.byTooltip('Search (⌘F)')).hitTestable();
  await ui.until('the Transcript tab', () => tab.evaluate().isNotEmpty);
  await ui.click(tab);
  await ui.until('the transcript', () => search.evaluate().isNotEmpty);
  await ui.click(search);
  expect(listenerTypes, isTrue);
  await ui.press(LogicalKeyboardKey.digit8);
  expect(player.position, length * 40 ~/ 100, reason: 'typing goes nowhere');
  await ui.press(LogicalKeyboardKey.escape);

  // Full screen, with its controls away: the bar alone comes up to say where.
  await ui.press(LogicalKeyboardKey.keyF);
  await ui.until('full screen', () => page.hitTestable().evaluate().isEmpty);
  final leave = find.byTooltip('Leave full screen (F)').hitTestable();
  final bar = find.byType(Scrubber);
  await ui.until('the controls gone', () => leave.evaluate().isEmpty && bar.evaluate().isEmpty);
  await goes(LogicalKeyboardKey.digit7, 70);
  expect(bar, findsOneWidget);
  expect(leave, findsNothing);
  await ui.until('the bar gone', () => bar.evaluate().isEmpty);
  await goes(LogicalKeyboardKey.numpad2, 20);
});
