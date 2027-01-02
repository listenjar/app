// An iPhone Duo, closed, opened, half closed as a book, upright and half
// closed as a laptop: the tabs are where iOS puts an app's bars, clear of what
// floats beside them, the show picked on the open phone is still in front as
// it closes, and nothing lies on the fold. That it all fits is the test's own
// to say: a layout too narrow for what's in it fails it.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/main.dart' show App;
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying;
import 'package:desktop/shared_links.dart' show IncomingLinks;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/show_page.dart' show ShowPage;
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodCall, StandardMethodCodec;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

/// Each window, and what ios/Runner/Duo.swift says of it, as iOS 27.3 does.
typedef _Pose = ({Size size, Map<String, Object> shape});
const _Pose _closed = (size: Size(466, 678), shape: {'right': [385.0, 180.0, 56.0, 463.0]});
const _Pose _open = (size: Size(951, 669), shape: {'right': [872.0, 124.0, 56.0, 511.0], 'fold': [435.5, 0.0, 40.0, 669.0], 'bent': false});
final _Pose _book = (size: _open.size, shape: {..._open.shape, 'bent': true});
const _Pose _upright = (size: Size(669, 951), shape: {'fold': [0.0, 455.5, 669.0, 40.0], 'bent': false});
final _Pose _laptop = (size: _upright.size, shape: {..._upright.shape, 'bent': true});

void main() => uiTest('an iPhone Duo keeps its tabs by the thumb and the fold clear, however it’s held', (ui) async {
  final tester = ui.tester;
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  await tester.pumpWidget(const SizedBox());
  await tester.pumpWidget(App(services: ui.services, links: IncomingLinks(const [])));

  Future<void> hold(_Pose pose) async {
    await ui.window(pose.size);
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'listenjar/duo', const StandardMethodCodec().encodeMethodCall(MethodCall('shape', pose.shape)), (_) {});
    await tester.pumpAndSettle();
  }

  Finder named(String type) => find.byWidgetPredicate((w) => '${w.runtimeType}' == type);
  final bar = named('_SideBar');
  final panel = named('_Sidebar');
  final mini = find.byType(MiniPlayer);
  final show = find.byType(ShowPage).hitTestable();
  final row = find.descendant(of: panel, matching: find.text(Podcasts.show));

  await hold(_open);
  expect(panel, findsNothing, reason: 'nothing followed: the page has its room');
  expect(bar, findsOneWidget);

  final player = ui.services.player;
  final podcast = await ui.services.podcasts.follow(ui.podcast.feed, CancellationToken());
  await player.playEpisode(ui.services.library.episodes(podcast.id).single);
  await ui.until('the episode playing', () => player.playing && !player.loading);
  await player.pause();

  await hold(_closed);
  expect(find.byType(NavigationBar), findsNothing);
  expect(panel, findsNothing);
  expect(tester.getRect(mini).right, lessThan(tester.getRect(bar).left));

  // The tabs stay, and the shows come.
  await hold(_open);
  expect(tester.getRect(mini).right, lessThan(tester.getRect(bar).left));
  await ui.click(row);
  expect(show, findsOneWidget);

  await hold(_book);
  final fold = Rect.fromLTWH(435.5, 0, 40, _book.size.height);
  expect(tester.getRect(panel).right, lessThanOrEqualTo(fold.left + 12), reason: 'but for its edge’s grip');
  expect(tester.getRect(mini).left, greaterThanOrEqualTo(fold.right));

  // Closed, it's still in front, a step from Library.
  await hold(_closed);
  expect(show, findsOneWidget);
  await ui.click(find.byTooltip('Back').hitTestable());
  expect(show, findsNothing);

  await hold(_upright);
  expect(bar, findsNothing);
  final tabs = tester.widget<NavigationBar>(find.byType(NavigationBar));
  expect(tabs.selectedIndex, 1, reason: Section.library.label);

  await hold(_laptop);
  await ui.click(mini);
  final play = find.descendant(of: find.byType(NowPlaying), matching: find.byTooltip('Play (Space)'));
  expect(tester.getRect(play.hitTestable()).top, greaterThanOrEqualTo(475.5), reason: 'the controls lie below the fold');
  debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
});
