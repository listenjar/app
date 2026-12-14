// Rotating a phone to landscape while watching a video played from Search
// never focuses Search's field or raises the software keyboard over the video,
// and opening Now Playing or full screen leaves no text field waiting to raise
// the keyboard when closed.
import 'package:desktop/keys.dart' show listenerTypes;
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest(
  'rotating to landscape while watching a video from Search keeps the keyboard down',
  size: const Size(393, 852),
  before: (_) => const YouTube().playlist('PLrotatevideoaaaa', const [(id: 'drotate0001', title: 'Rotate cleanly')]),
  (ui) async {
    final tester = ui.tester;
    final player = ui.services.player;
    final watch = ui.services.watch;

    // Open Search in portrait, raise the keyboard, paste a YouTube video, and play.
    await ui.click(find.descendant(of: find.byType(NavigationBar), matching: find.text('Search')));
    final field = find.byType(TextField).hitTestable();
    await tester.showKeyboard(field);
    await tester.enterText(field, 'https://www.youtube.com/watch?v=drotate0001');
    await tester.pump();
    expect(listenerTypes, isTrue, reason: 'typing in Search focuses its field');
    expect(tester.testTextInput.isVisible, isTrue, reason: 'the keyboard is up while typing');
    await ui.until('the video result', () => find.widgetWithText(ResultRow, 'Rotate cleanly').hitTestable().evaluate().isNotEmpty);

    await ui.click(find.byTooltip('Play').hitTestable());
    await ui.until('the video playing', () => (player.playing && !player.loading) || player.problem != null);
    expect(player.problem, isNull, reason: 'error=${player.error}');
    expect(player.playing, isTrue);
    expect(listenerTypes, isFalse, reason: 'playing hides the keyboard');
    expect(tester.testTextInput.isVisible, isFalse);

    // Open Now Playing from the mini player and enter full screen.
    await ui.click(find.byType(MiniPlayer).hitTestable());
    await ui.until('Now Playing', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);
    await ui.until('the picture', () => watch.picture != null);

    await ui.press(LogicalKeyboardKey.keyF);
    await ui.until('full screen', () => find.byType(NowPlaying).hitTestable().evaluate().isEmpty);

    // Rotate the phone to landscape (crossing wideWidth): Search behind full
    // screen must not steal focus or raise the keyboard.
    tester.view.physicalSize = const Size(852, 393);
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(listenerTypes, isFalse, reason: 'rotating to landscape keeps focus out of Search');
    expect(tester.testTextInput.isVisible, isFalse, reason: 'rotating to landscape keeps the keyboard down');

    // Leave full screen and rotate back to portrait.
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('Now Playing back', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);
    tester.view.physicalSize = const Size(393, 852);
    await tester.pump();
    await tester.pump();
    expect(listenerTypes, isFalse);
    expect(tester.testTextInput.isVisible, isFalse);

    // Close Now Playing, focus Search again, then open Now Playing straight
    // from the mini player: opening drops focus so closing does not bring the
    // keyboard back.
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('Now Playing closed', () => find.byType(NowPlaying).evaluate().isEmpty);
    await tester.showKeyboard(field);
    await tester.pump();
    expect(listenerTypes, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);

    await ui.click(find.byType(MiniPlayer).hitTestable());
    await ui.until('Now Playing again', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);
    expect(listenerTypes, isFalse, reason: 'opening Now Playing hides the keyboard');
    expect(tester.testTextInput.isVisible, isFalse);

    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('Now Playing closed again', () => find.byType(NowPlaying).evaluate().isEmpty);
    await tester.pump();
    expect(listenerTypes, isFalse, reason: 'closing Now Playing does not raise the keyboard');
    expect(tester.testTextInput.isVisible, isFalse);
  },
);
