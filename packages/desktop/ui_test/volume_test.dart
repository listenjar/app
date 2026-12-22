// The volume, on a computer: a speaker in the mini player and in Now
// Playing's transport row. A click or M mutes and unmutes; over it, a short
// slider floats up on glass, and the wheel turns it up and down. What it's
// set to is kept on this device; turning it up unmutes.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/main.dart' show control;
import 'package:desktop/now_playing.dart' show NowPlaying, VolumeButton;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('the speaker mutes with a click or M, and its slider and the wheel set the volume and keep it', (ui) async {
  final (player, library, tester) = (ui.services.player, ui.services.library, ui.tester);
  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Loud and quiet'), CancellationToken());
  await player.playEpisode(library.episodes(show.id).first);
  await ui.until('playing', () => player.playing && !player.loading);
  expect((player.volume, player.muted), (1.0, false), reason: 'full and on, to start');

  // The mini player's speaker mutes, and unmutes.
  final mini = find.byType(VolumeButton).hitTestable();
  await ui.until('the mini player’s speaker', () => mini.evaluate().isNotEmpty);
  await ui.click(mini.first);
  expect(player.muted, isTrue);
  await ui.click(mini.first);
  expect(player.muted, isFalse);

  // In Now Playing, M does it.
  await ui.nowPlaying();
  final speaker = find.descendant(of: find.byType(NowPlaying), matching: find.byType(VolumeButton)).hitTestable();
  await ui.until('the speaker by the speed', () => speaker.evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.keyM);
  expect((player.muted, library.muted), (true, true), reason: 'muted, and kept');

  // Over the speaker, its slider floats up, showing nothing while muted.
  final slider = find.byKey(const ValueKey('volume'));
  expect(slider, findsNothing, reason: 'no slider till the pointer’s over it');
  final mouse = TestPointer(7, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(mouse.hover(tester.getCenter(speaker)));
  await ui.until('the slider', () => slider.hitTestable().evaluate().isNotEmpty);
  expect(tester.widget<Slider>(slider).value, 0, reason: 'muted shows as nothing');
  expect(tester.getRect(slider).bottom, lessThan(tester.getRect(speaker).top), reason: 'above the speaker');

  // Whoever tests the app mutes it the same way, and the slider shows it.
  await ui.press(LogicalKeyboardKey.keyM);
  await ui.until('the slider at full', () => tester.widget<Slider>(slider).value == 1);
  control(ui.services, const {'action': 'mute'});
  await ui.until('the slider at nothing', () => tester.widget<Slider>(slider).value == 0);
  expect((player.muted, library.muted), (true, true), reason: 'muted, and kept');

  // A click a quarter of the way up sets it there, and unmutes.
  final track = tester.getRect(slider);
  await tester.tapAt(Offset(track.center.dx, track.bottom - track.height / 4), kind: PointerDeviceKind.mouse);
  await tester.pump();
  expect(player.muted, isFalse, reason: 'turning it up unmutes');
  expect(player.volume, closeTo(0.25, 0.1));
  expect(library.volume, closeTo(0.25, 0.1), reason: 'kept on this device');

  // The wheel, a notch up and two down, a twentieth each.
  final before = player.volume;
  await tester.sendEventToBinding(mouse.hover(tester.getCenter(speaker)));
  await tester.sendEventToBinding(mouse.scroll(const Offset(0, -20)));
  await tester.pump();
  expect(player.volume, closeTo(before + 0.05, 0.001));
  await tester.sendEventToBinding(mouse.scroll(const Offset(0, 20)));
  await tester.sendEventToBinding(mouse.scroll(const Offset(0, 20)));
  await tester.pump();
  expect(player.volume, closeTo(before - 0.05, 0.001));

  // Away from both, it goes.
  await tester.sendEventToBinding(mouse.hover(const Offset(640, 120)));
  await ui.until('the slider gone', () => slider.evaluate().isEmpty);

  // Muted at nothing, unmuting brings it back at half, not silent.
  await player.setVolume(0);
  await ui.press(LogicalKeyboardKey.keyM);
  await ui.press(LogicalKeyboardKey.keyM);
  expect((player.muted, player.volume), (false, 0.5));
},
  // A computer's window, wide enough for the mini player's controls.
  size: const Size(1280, 800),
);
