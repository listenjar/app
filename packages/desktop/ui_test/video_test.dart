// A podcast with video: Now Playing shows it unless the listener would rather
// listen, which each show remembers, and out of sight it's audio.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/watch_view.dart' show WatchTabs;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_picture.dart';
import 'harness/silent_player.dart';

void main() => uiTest('a podcast’s video plays while it’s seen, and its audio otherwise', (ui) async {
  final player = ui.services.player;
  final watch = ui.services.watch;
  Future<void> play(String title, {required bool video}) async {
    final show = await ui.services.podcasts.follow(ui.podcast.feedOf(title, video: video), CancellationToken());
    await player.playEpisode(ui.services.library.episodes(show.id).single);
    await ui.until('$title playing', () => player.playing && !player.loading);
  }

  Finder tab(String name) => find.descendant(of: find.byType(WatchTabs), matching: find.text(name)).hitTestable();
  Future<void> picture(String why) => ui.until('the picture $why', () => watch.picture != null);
  Future<void> noPicture(String why) => ui.until('no picture $why', () => SilentPicture.shown.isEmpty);

  await play('Only heard', video: false);
  expect(SilentSound.loaded.last, ui.podcast.audio);
  await ui.nowPlaying();
  expect(find.byType(WatchTabs), findsNothing, reason: 'an episode without video has no tabs');
  await ui.press(LogicalKeyboardKey.escape);

  await play('Seen too', video: true);
  expect(SilentPicture.shown, isEmpty, reason: 'nobody looks');
  await ui.nowPlaying();
  await picture('in Now Playing');
  expect(watch.choices.map((c) => c.lines), [1080, 360]);
  expect(SilentSound.loaded.last, isNot(ui.podcast.audio), reason: 'the sound is the video’s own');

  await ui.press(LogicalKeyboardKey.keyF);
  expect(find.byType(NowPlaying).hitTestable(), findsNothing, reason: 'F fills the screen');
  await ui.press(LogicalKeyboardKey.escape);
  expect(find.byType(NowPlaying).hitTestable(), findsOneWidget, reason: 'Escape leaves full screen alone');

  // The window closes, and opens.
  ui.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  watch.windowOpen = () => false;
  ui.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  await noPicture('with the window closed');
  expect(player.playing, isTrue, reason: 'the sound plays on');
  watch.windowOpen = () => true;
  ui.tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
  await ui.back();
  await picture('back');

  await ui.click(tab('Audio'));
  await noPicture('on the Audio tab');
  await ui.until('the audio', () => SilentSound.loaded.last == ui.podcast.audio);
  expect(player.playing, isTrue);
  await ui.press(LogicalKeyboardKey.escape);
  await ui.sidebar(Section.home.label);

  await play('Seen as well', video: true);
  await ui.nowPlaying();
  await picture('of another show');
  await ui.press(LogicalKeyboardKey.escape);
  await picture('in the mini player');

  await play('Seen too', video: true);
  expect(SilentSound.loaded.last, ui.podcast.audio, reason: 'the show is on its Audio tab still');
  await noPicture('of the show that’s listened to');
  await ui.nowPlaying();
  await ui.click(tab('Video'));
  await picture('on the Video tab');
});
