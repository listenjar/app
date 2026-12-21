// Swiping the mini player up and back down to rest, or a hair above it, or
// swiping Now Playing all the way down, settles cleanly without driving a
// disposed route controller.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying;

import 'harness/harness.dart';

void main() => uiTest('swiping the mini player back to rest does not crash', (ui) async {
  final player = ui.services.player;
  final show = await ui.services.podcasts.follow(ui.podcast.feed, CancellationToken());
  await player.playEpisode(ui.services.library.episodes(show.id).single);
  await ui.until('the episode playing', () => player.playing && !player.loading);

  final mini = find.byType(MiniPlayer);
  await ui.until('the mini player', () => mini.evaluate().isNotEmpty);
  await ui.tester.pumpAndSettle();

  // Lift the mini player into the overlay, bring it all the way back down to
  // 0, and let go.
  final backToRest = await ui.tester.startGesture(ui.tester.getCenter(mini));
  await backToRest.moveBy(const Offset(0, -40));
  await ui.tester.pump();
  await backToRest.moveBy(const Offset(0, -40));
  await ui.tester.pump();
  expect(find.byType(NowPlaying), findsOneWidget);
  await backToRest.moveBy(const Offset(0, 80));
  await ui.tester.pump();
  await backToRest.up();
  await ui.tester.pumpAndSettle();
  expect(find.byType(NowPlaying), findsNothing);

  // Lift it, bring it back to a hair above rest, and let go: the way down
  // from there takes no time. The first move only starts the drag.
  final nearRest = await ui.tester.startGesture(ui.tester.getCenter(mini));
  await nearRest.moveBy(const Offset(0, -40));
  await ui.tester.pump();
  await nearRest.moveBy(const Offset(0, -40));
  await ui.tester.pump();
  expect(find.byType(NowPlaying), findsOneWidget);
  await nearRest.moveBy(const Offset(0, 39.9995));
  await ui.tester.pump();
  await nearRest.up();
  await ui.tester.pumpAndSettle();
  expect(find.byType(NowPlaying), findsNothing);

  // Lift past a third of the screen to open Now Playing, then drag its grip
  // all the way down past 0 and let go.
  final open = await ui.tester.startGesture(ui.tester.getCenter(mini));
  await open.moveBy(const Offset(0, -40));
  await ui.tester.pump();
  await open.moveBy(const Offset(0, -320));
  await ui.tester.pump();
  await open.up();
  await ui.tester.pumpAndSettle();
  expect(find.byType(NowPlaying), findsOneWidget);

  // Its grip is its top bar, wherever the layout puts it: beside Close.
  final dismiss = await ui.tester.startGesture(ui.tester.getCenter(find.byTooltip('Close (Esc)')) + const Offset(200, 0));
  await dismiss.moveBy(const Offset(0, 40));
  await ui.tester.pump();
  await dismiss.moveBy(const Offset(0, 900));
  await ui.tester.pump();
  await dismiss.up();
  await ui.until('Now Playing to close', () => find.byType(NowPlaying).evaluate().isEmpty);
});
