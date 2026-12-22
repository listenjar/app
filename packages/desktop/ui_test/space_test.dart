// Space plays and pauses wherever the listener is in the window, except
// while they type.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/downloads_page.dart' show DownloadsPage;
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/shell.dart' show Section, Shell;
import 'package:desktop/show_page.dart' show ShowPage;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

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

  await ui.sidebar(Podcasts.show);
  await toggles('on a show the sidebar opened');
  await ui.sidebar(Section.library.label);
  await toggles('back in Library from a show the sidebar opened');

  await ui.sidebar(Section.search.label);
  await ui.click(find.byType(TextField).hitTestable());
  await ui.press(LogicalKeyboardKey.space);
  expect(player.playing, isTrue, reason: 'space types in a text field');
  await ui.sidebar(Section.library.label);
  await toggles('in Library, having typed in Search');
  await ui.sidebar(Section.search.label);
  await toggles('back in Search, its field left');

  await ui.click(find.byTooltip('Now Playing'));
  expect(find.byType(NowPlaying), findsOneWidget);
  await toggles('in Now Playing');
  await ui.press(LogicalKeyboardKey.escape);
  await ui.until('Now Playing to close', () => find.byType(NowPlaying).evaluate().isEmpty);
  await toggles('with Now Playing closed');

  await ui.away(() {});
  await toggles('back from another app');

  // The window is back, and Flutter hasn't heard: focus stays parked outside
  // every page.
  await ui.away(() {}, back: false);
  expect(FocusManager.instance.primaryFocus, FocusManager.instance.rootScope);
  await toggles('with the window back and Flutter not told');
  await ui.press(LogicalKeyboardKey.arrowDown, alt: true);
  expect(find.byType(DownloadsPage).hitTestable(), findsOneWidget, reason: 'the other keys work too');
  await ui.back();
  await ui.sidebar(Section.library.label);

  // A question over the window, with focus in none of its fields.
  final context = ui.tester.element(find.byType(Shell));
  unawaited(showDialog<void>(context: context, builder: (_) => const AlertDialog(title: Text('A question'))));
  await ui.until('the question', () => find.text('A question').evaluate().isNotEmpty);
  await toggles('with a question open');
  await ui.away(() {}, back: false);
  await toggles('with a question open and Flutter not told');
  await ui.back();
  await ui.press(LogicalKeyboardKey.escape);
  await ui.until('the question to close', () => find.text('A question').evaluate().isEmpty);
  await toggles('with the question closed');

  // Held, space counts once, and presses nothing that has focus.
  await ui.tester.sendKeyDownEvent(LogicalKeyboardKey.space);
  for (var i = 0; i < 4; i++) {
    await ui.tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
  }
  await ui.tester.sendKeyUpEvent(LogicalKeyboardKey.space);
  expect(player.playing, isFalse, reason: 'space held pauses once');
  await ui.press(LogicalKeyboardKey.space);

  // What has focus goes while another app is in front: the show is
  // unfollowed on another device.
  final other = await ui.services.podcasts.follow(ui.podcast.feedOf('A show that goes'), CancellationToken());
  await ui.until('its row', () => find.text(other.title).evaluate().isNotEmpty);
  await ui.sidebar(other.title);
  bool onShow() => FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<ShowPage>() != null;
  for (var i = 0; i < 100 && !onShow(); i++) {
    await ui.press(LogicalKeyboardKey.tab);
  }
  expect(onShow(), isTrue, reason: 'tab reaches the show’s page');
  await ui.away(() => ui.services.podcasts.unfollow(other));
  expect(find.byType(ShowPage), findsNothing);
  await toggles('back from another app, with what had focus gone');
});
