// A podcast with video: Now Playing shows it unless the listener would rather
// listen, which each show remembers, and out of sight it's audio. Where the
// listener jumps, picture and sound go together.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show NowPlaying, Scrubber;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/watch_view.dart' show WatchFrame, WatchPicture, WatchTabs;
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

  // Three quick jumps: the picture goes where the sound does, not ahead of it
  // to wait there, and the sound waits for it.
  final arrives = Completer<void>();
  SilentPicture.arrival = arrives.future;
  addTearDown(() => SilentPicture.arrival = null);
  final jumped = player.position + ui.services.library.settings.skipForward * 3;
  for (var i = 0; i < 3; i++) {
    await ui.press(LogicalKeyboardKey.arrowRight);
  }
  expect(player.position, jumped);
  expect(watch.picture!.position, jumped, reason: 'the picture goes to the same moment');
  expect(player.playing, isTrue);
  expect(player.advancing, isFalse, reason: 'the sound waits for the picture');
  arrives.complete();
  await ui.until('both playing on', () => player.advancing);
  expect(watch.picture!.position, jumped);

  // A picture the network doesn't bring: the sound plays on without it.
  SilentPicture.arrival = Completer<void>().future;
  await ui.press(LogicalKeyboardKey.arrowRight);
  final held = Stopwatch()..start();
  await ui.until('the sound playing on by itself', () => player.advancing);
  expect(held.elapsed, lessThan(const Duration(seconds: 4)));
  SilentPicture.arrival = null;
  await ui.press(LogicalKeyboardKey.arrowLeft);
  await ui.until('both playing on again', () => player.advancing);

  await ui.press(LogicalKeyboardKey.keyF);
  expect(find.byType(NowPlaying).hitTestable(), findsNothing, reason: 'F fills the screen');
  await ui.press(LogicalKeyboardKey.escape);
  expect(find.byType(NowPlaying).hitTestable(), findsOneWidget, reason: 'Escape leaves full screen alone');

  // Double-clicking the video fills the screen, and holding Escape leaves full
  // screen once without closing Now Playing underneath.
  final videoCenter = ui.tester.getCenter(find.byType(WatchFrame));
  await ui.doubleClick(videoCenter);
  await ui.until('double-click enters full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isEmpty);
  expect(player.playing, isTrue, reason: 'double-click leaves playback running');
  await ui.tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
  await ui.tester.sendKeyRepeatEvent(LogicalKeyboardKey.escape);
  await ui.tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
  await ui.until('Escape leaves full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);
  expect(find.byType(NowPlaying).hitTestable(), findsOneWidget, reason: 'held Escape does not close Now Playing');

  // Double-clicking inside full screen leaves it too: in the middle of its
  // picture, the only one in sight, clear of its controls.
  await ui.doubleClick(videoCenter);
  await ui.until('second double-click enters full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isEmpty);
  await ui.doubleClick(ui.tester.getCenter(find.byType(WatchPicture)));
  await ui.until('double-click leaves full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);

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

  // A phone: the tabs sit in the bar's middle, with as many of its buttons
  // as fit beside them and the rest in More.
  final tester = ui.tester;
  Finder inPlayer(Finder finder) => find.descendant(of: find.byType(NowPlaying), matching: finder).hitTestable();
  final more = inPlayer(find.byTooltip('More'));
  for (final width in const [430.0, 393.0, 375.0, 360.0, 320.0]) {
    await ui.window(Size(width, 852));
    final tabs = tester.getRect(find.byType(WatchTabs));
    expect(tabs.center.dx, moreOrLessEquals(width / 2), reason: 'the tabs in the middle at $width');
    for (final tip in ['Close (Esc)', 'Share', 'More']) {
      for (final button in inPlayer(find.byTooltip(tip)).evaluate()) {
        final rect = tester.getRect(find.byElementPredicate((e) => e == button));
        expect(rect.overlaps(tabs), isFalse, reason: '$tip clear of the tabs at $width');
        expect(rect.right, lessThanOrEqualTo(width), reason: '$tip on screen at $width');
      }
    }
    final shareInBar = inPlayer(find.byTooltip('Share')).evaluate().isNotEmpty;
    if (width >= 375) {
      expect(shareInBar, isTrue, reason: 'Share stays beside More on phone widths ($width)');
    }
    await ui.click(more);
    expect(
      find.widgetWithText(MenuItemButton, 'Share…'),
      shareInBar ? findsNothing : findsOneWidget,
      reason: shareInBar ? 'Share not duplicated in More at $width' : 'Share folds once into More at $width',
    );
    await ui.click(more);
  }

  // Switching tabs moves nothing under the frame. Tapped as they are: a
  // click would scroll the page to bring the tab into view.
  await ui.window(const Size(393, 852));
  final scrubber = find.byType(Scrubber);
  final at = tester.getTopLeft(scrubber);
  await tester.tap(tab('Audio'));
  await noPicture('on the Audio tab');
  expect(tester.getTopLeft(scrubber), at, reason: 'the cover in the picture’s frame');
  await tester.tap(tab('Video'));
  await picture('on the Video tab');
  expect(tester.getTopLeft(scrubber), at);

  // Pushed up, the picture shrinks into a strip under the bar and stays in
  // view; the strip takes the page back to the top.
  await ui.window(const Size(393, 400));
  // The clicks above brought what they clicked into view, scrolling the page
  // under the bar a little: back to its top, the picture whole.
  final page = tester.state<ScrollableState>(find.descendant(of: find.byType(CustomScrollView), matching: find.byType(Scrollable)).first);
  page.position.jumpTo(0);
  await tester.pump();
  final frame = find.byType(WatchFrame);
  final whole = tester.getRect(frame);
  await tester.timedDrag(inPlayer(find.byType(CustomScrollView)), const Offset(0, -400), const Duration(milliseconds: 500));
  final top = inPlayer(find.byTooltip('Back to the top'));
  await ui.until('the strip', () => top.evaluate().isNotEmpty);
  expect(tester.getRect(frame).height, moreOrLessEquals(64), reason: 'the picture in the strip');
  expect(tester.getRect(frame).top, whole.top, reason: 'still under the bar');
  expect(watch.picture, isNotNull, reason: 'still showing');
  await ui.click(top);
  await ui.until('the picture whole', () => tester.getRect(frame) == whole);
});
