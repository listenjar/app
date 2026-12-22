// Up Next is in Now Playing, on a phone and a computer alike: its last tab, on
// one line with the other three on any screen, where episodes are reordered,
// removed and played. With nothing loaded there's no Now Playing: what waits
// is in the mini player, which plays the first and opens the list.
import 'dart:convert' show utf8;
import 'dart:io' show HttpClient;

import 'package:desktop/links.dart' show parseAppLink;
import 'package:desktop/now_playing.dart' show MiniPlayer, NowPlaying;
import 'package:desktop/rss.dart' show parseFeed;
import 'package:desktop/shared_links.dart' show openAppAddress;
import 'package:desktop/shell.dart' show Shell;
import 'package:desktop/ui.dart' show EpisodeSheet;
import 'package:desktop/up_next.dart' show UpNextSliver;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryMouseButton;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('Up Next is the last tab in Now Playing, and in the mini player while nothing is loaded', (ui) async {
  final (tester, library, player) = (ui.tester, ui.services.library, ui.services.player);

  // Episodes with everything a tab can show: a transcript, and chapters in
  // their notes, which the host's feed has none of.
  final feed = ui.podcast.feedOf('All four', transcript: true, episodes: 5);
  final answer = await (await HttpClient().getUrl(feed)).close();
  final xml = (await utf8.decodeStream(answer)).replaceAll(
    '</item>', '<description>&lt;p&gt;00:00 It starts&lt;/p&gt;&lt;p&gt;05:00 Halfway&lt;/p&gt;</description></item>');
  final show = library.subscribe('$feed', parseFeed(utf8.encode(xml)));
  final [first, second, third, fourth, _] = library.episodes(show.id);
  List<int> waiting() => [for (final e in library.queue) e.id];

  Finder inBar(Finder finder) => find.descendant(of: find.byType(MiniPlayer), matching: finder).hitTestable();
  Finder inList(Finder finder) => find.descendant(of: find.byType(UpNextSliver), matching: finder).hitTestable();
  Finder inPlayer(Finder finder) => find.descendant(of: find.byType(NowPlaying), matching: finder).hitTestable();
  Future<void> toUpNext() => openAppAddress(tester.element(find.byType(Shell, skipOffstage: false)), parseAppLink('https://app.listenjar.com/up-next')!);

  // Nothing loaded, nothing waiting: no bar.
  expect(inBar(find.textContaining('Up Next')), findsNothing);
  library.playLast([first.id, second.id, third.id]);
  for (final size in const [Size(390, 760), Size(1200, 800)]) {
    await ui.window(size);
    await ui.until('what waits, at $size', () => inBar(find.text('Up Next · 3')).evaluate().isNotEmpty);
    await ui.click(inBar(find.text(first.title)));
    expect(find.byType(NowPlaying), findsNothing);
    expect(inList(find.text(third.title)), findsOneWidget, reason: 'the list, at $size');
    await ui.press(LogicalKeyboardKey.escape);
    expect(inList(find.text(third.title)), findsNothing);
  }
  await toUpNext();
  await ui.until('the list at its address', () => inList(find.text(third.title)).evaluate().isNotEmpty);
  await toUpNext();
  await tester.pumpAndSettle();
  expect(find.byType(UpNextSliver), findsOneWidget, reason: 'asked for twice, it opens once');

  // A tap plays one, and leaves the sheet.
  await ui.click(inList(find.text(second.title)));
  await ui.until('the second playing', () => player.current?.id == second.id && player.playing && !player.loading);
  expect(waiting(), [first.id, third.id]);
  expect(inList(find.text(third.title)), findsNothing, reason: 'the sheet is closed');
  library.playLast([fourth.id]);

  await toUpNext();
  await ui.until('Now Playing on Up Next', () => inPlayer(find.textContaining('3 episodes')).evaluate().isNotEmpty);
  const labels = ['Transcript', 'Chapters', 'Show notes', 'Up Next'];
  Finder tab(String label) => inPlayer(find.text(label));
  await ui.until('every tab', () => labels.every((label) => tab(label).evaluate().length == 1));

  // All four on one line and on screen, with none to scroll to.
  for (final width in const [360.0, 390.0, 430.0, 800.0, 900.0, 1200.0, 1600.0]) {
    await ui.window(Size(width, 844));
    final titles = [for (final label in labels) tester.getRect(tab(label))];
    for (final (i, title) in titles.indexed) {
      expect(title.center.dy, moreOrLessEquals(titles.first.center.dy, epsilon: 1), reason: '${labels[i]} on the line at $width');
      expect(title.left, greaterThan(i == 0 ? 0 : titles[i - 1].right), reason: '${labels[i]} in its place at $width');
      final target = tester.getSize(find.ancestor(of: tab(labels[i]), matching: find.byType(InkWell)).first);
      expect(target.height, greaterThanOrEqualTo(44), reason: '${labels[i]} is a finger’s height at $width');
    }
    expect(titles.first.left, moreOrLessEquals(tester.getRect(inPlayer(find.textContaining('3 episodes'))).left, epsilon: 1), reason: 'over the list at $width');
    final count = tester.getRect(inPlayer(find.text('3')).first);
    expect(count.left, greaterThan(titles.last.right), reason: 'how many wait, after Up Next at $width');
    expect(count.right, lessThanOrEqualTo(width - 16), reason: 'on screen at $width');
  }

  // Dragged by its handle, removed by its ✕, and played by a tap, on both.
  for (final size in const [Size(1200, 844), Size(390, 844)]) {
    await ui.window(size);
    library
      ..clearQueue()
      ..playLast([first.id, third.id, fourth.id]);
    await player.playEpisode(second);
    await tester.pump();
    final grip = inList(find.ancestor(
      of: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == 'Move ${fourth.title}'),
      matching: find.byType(ReorderableDragStartListener),
    ));
    // On a phone the list is under the player, on the same page.
    if (size.width < 760) {
      await tester.drag(inPlayer(find.byType(CustomScrollView)), const Offset(0, -500));
      await tester.pumpAndSettle();
    }
    await ui.until('its handle at $size', () => grip.evaluate().isNotEmpty);
    final height = tester.getTopLeft(inList(find.text(fourth.title))).dy - tester.getTopLeft(inList(find.text(third.title))).dy;
    await tester.timedDrag(grip, Offset(0, -2.2 * height), const Duration(milliseconds: 400));
    await ui.until('the last one first, at $size', () => waiting().first == fourth.id);
    await tester.pumpAndSettle();
    expect(waiting(), [fourth.id, first.id, third.id]);

    await ui.click(inList(find.byTooltip('Remove from Up Next')).first);
    expect(waiting(), [first.id, third.id], reason: 'removed at $size');

    await ui.click(inList(find.text(third.title)));
    await ui.until('the third playing, at $size', () => player.current?.id == third.id && player.playing && !player.loading);
    expect(waiting(), [first.id]);
    expect(find.byType(NowPlaying), findsOneWidget);
    expect(inList(find.text(first.title)), findsOneWidget, reason: 'still on Up Next at $size');
  }

  await ui.click(inList(find.text('Clear')));
  expect(waiting(), isEmpty);
  await ui.until('an empty list saying so', () => inList(find.textContaining('Nothing up next')).evaluate().isNotEmpty);

  // Its address, with an episode's notes over the player, goes back to the
  // player already open.
  final notes = find.byType(EpisodeSheet);
  library.playLast([first.id]);
  await ui.until('one waiting', () => inList(find.text(first.title)).evaluate().isNotEmpty);
  await tester.tap(inList(find.text(first.title)), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  await ui.until('its notes, right-clicked', () => notes.evaluate().isNotEmpty);
  await toUpNext();
  await ui.until('its notes closed', () => notes.evaluate().isEmpty);
  expect(find.byType(NowPlaying, skipOffstage: false), findsOneWidget);

  // Playback stops with its notes over the player: the player closes, not the
  // notes, and what waits is back in the mini player.
  await ui.hold(inList(find.text(first.title)));
  expect(notes, findsOneWidget, reason: 'held, its notes open');
  await player.stop();
  await ui.until('the player closed', () => find.byType(NowPlaying, skipOffstage: false).evaluate().isEmpty);
  expect(notes, findsOneWidget);
  await ui.press(LogicalKeyboardKey.escape);
  expect(inBar(find.text('Up Next · 1')), findsOneWidget);
});
