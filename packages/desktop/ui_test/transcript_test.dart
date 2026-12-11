// A feed's transcript (podcast:transcript): Now Playing reads it beside the
// episode, or in a tab under it on a phone; a tap on a line plays from it,
// search counts what it finds, a drag selects words to copy or share, and
// over the episode's video it's captions.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/transcript_view.dart' show Captions, TranscriptView;
import 'package:desktop/watch_view.dart' show WatchFrame;
import 'package:material_ui/material_ui.dart';

import 'env/podcasts.dart' show transcriptLines;
import 'harness/harness.dart';

void main() => uiTest('a feed’s transcript reads along, plays from a tapped line, finds words, shares a quote and captions the video', (ui) async {
  final player = ui.services.player;
  final transcripts = ui.services.transcripts;
  final tester = ui.tester;
  Future<void> play(String title, {bool video = false, bool transcript = true}) async {
    final show = await ui.services.podcasts.follow(ui.podcast.feedOf(title, video: video, transcript: transcript), CancellationToken());
    await player.playEpisode(ui.services.library.episodes(show.id).single);
    await ui.until('$title playing', () => player.playing && !player.loading);
  }

  Finder line(int i) =>
    find.descendant(of: find.byType(TranscriptView), matching: find.textContaining(transcriptLines[i].text, findRichText: true)).hitTestable();
  Finder inPlayer(Finder finder) => find.descendant(of: find.byType(NowPlaying), matching: finder).hitTestable();
  final tab = inPlayer(find.text('Transcript'));

  // A window of [size]: what's laid out in it and what the app is told of
  // it alike.
  final view = tester.view.physicalSize;
  addTearDown(() async {
    tester.view.physicalSize = view;
    await tester.binding.setSurfaceSize(null);
  });
  Future<void> window(Size size) async {
    tester.view.physicalSize = size;
    await tester.binding.setSurfaceSize(size);
    await tester.pump();
  }

  // A computer's, wide enough for the panel beside the player.
  await window(const Size(1280, 800));

  // A feed without one: nothing to read.
  await play('Unwritten', transcript: false);
  await ui.until('its transcripts looked for', () => transcripts.episode != null && !transcripts.looking);
  await ui.nowPlaying();
  expect(tab, findsNothing, reason: 'no Transcript tab without a transcript');
  await ui.press(LogicalKeyboardKey.escape);

  // A feed with one: beside the episode, every line.
  await play('Written down');
  await ui.nowPlaying();
  await ui.until('the Transcript tab', () => tab.evaluate().isNotEmpty);
  await ui.click(tab);
  await ui.until('the transcript', () => line(0).evaluate().isNotEmpty);
  for (var i = 0; i < transcriptLines.length; i++) {
    expect(line(i), findsOneWidget, reason: 'line ${i + 1} shows');
  }

  // A tap on a line's first word plays from where the line starts.
  await player.pause();
  await tester.tapAt(tester.getTopLeft(line(2)) + const Offset(6, 10));
  await ui.until('playing from the tapped line', () => player.playing && player.position == transcriptLines[2].at);

  // Search: "nothing" is in three lines. It starts at the first one from
  // what's being said (the third line), Return steps on, round to the first,
  // and what isn't there says so.
  await ui.click(inPlayer(find.byTooltip('Search (⌘F)')));
  final field = inPlayer(find.descendant(of: find.byType(TranscriptView), matching: find.byType(TextField)));
  await tester.enterText(field, 'nothing');
  await tester.pump();
  expect(inPlayer(find.text('3 of 3')), findsOneWidget, reason: 'the last line’s, after the one being said');
  await ui.press(LogicalKeyboardKey.enter);
  expect(inPlayer(find.text('1 of 3')), findsOneWidget, reason: 'Return goes round to the first');
  await tester.enterText(field, 'everything');
  await tester.pump();
  expect(inPlayer(find.text('None')), findsOneWidget);
  await ui.press(LogicalKeyboardKey.escape);
  expect(field, findsNothing, reason: 'Escape closes the search');

  // A mouse dragged across a line selects its words whole, and a pill by
  // them copies them, or shares them from the sheet: this transcript is the
  // feed's, which listenjar.com can't read back, so its picture is the
  // moment's.
  Future<void> select(int i) async {
    final words = line(i);
    await tester.dragFrom(
      tester.getTopLeft(words) + const Offset(4, 12),
      Offset(tester.getSize(words).width - 8, 0),
      kind: PointerDeviceKind.mouse,
    );
    await ui.until('the pill', () => inPlayer(find.text('Share quote')).evaluate().isNotEmpty);
  }
  // What's copied, as the system's clipboard would get it: the tests have
  // none of their own.
  String? copied;
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
    return null;
  });
  // Paused, nothing else draws the words again: the pill shows all the
  // same once the drag ends. Dragged past the end of a line the first
  // paragraph wraps at, it's that line's words, not the next line's first.
  await player.pause();
  final paragraph = tester.renderObject<RenderParagraph>(line(0));
  final text = paragraph.text.toPlainText();
  double lineOf(int offset) => paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
  final onFirst = [for (final w in RegExp(r'\S+').allMatches(text)) if (lineOf(w.start) == lineOf(0)) w.group(0)!].join(' ');
  expect(onFirst, isNot(text.trim()), reason: 'the paragraph wraps');
  await tester.dragFrom(
    tester.getTopLeft(line(0)) + const Offset(4, 12),
    Offset(tester.getSize(line(0)).width + 40, 0),
    kind: PointerDeviceKind.mouse,
  );
  await ui.until('the pill, paused', () => inPlayer(find.text('Share quote')).evaluate().isNotEmpty);
  await ui.click(inPlayer(find.text('Copy')));
  expect(copied, onFirst, reason: 'the first line’s words, to its end and no further');
  // The third line is a paragraph of its own, minutes after the second.
  await select(2);
  await ui.click(inPlayer(find.text('Copy')));
  messenger.setMockMethodCallHandler(SystemChannels.platform, null);
  expect(copied, transcriptLines[2].text, reason: 'the line’s words, whole');
  expect(inPlayer(find.text('Share quote')), findsNothing, reason: 'copying lets them go');
  await select(2);
  await ui.click(inPlayer(find.text('Share quote')));
  final sheet = find.text('Share quote').hitTestable();
  await ui.until('the sheet', () => sheet.evaluate().isNotEmpty && find.text('Share…').hitTestable().evaluate().isNotEmpty);
  expect(find.textContaining('the picture shows 5:00'), findsOneWidget, reason: 'a feed’s transcript stays in the app');
  await ui.press(LogicalKeyboardKey.escape);
  await ui.until('the sheet closed', () => sheet.evaluate().isEmpty);
  // Past the note that they were copied, which covers the foot of a phone.
  await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);

  // A phone: the same tabs, under the player, still on the transcript. A
  // drag up on the words folds the page into the strip before they move, so
  // they fill what's left of the screen under the tabs, pinned there.
  await window(const Size(393, 852));
  final words = find.descendant(of: find.byType(TranscriptView), matching: find.byType(Scrollable)).first;
  await ui.until('the transcript under the player', () => words.evaluate().isNotEmpty);
  final page = tester.state<ScrollableState>(find.ancestor(of: words, matching: find.byType(Scrollable)).first).position;
  expect(page.pixels, 0, reason: 'the page opens at its top');
  // Its first line peeks in at the foot of the screen.
  final first = find.descendant(of: find.byType(TranscriptView), matching: find.textContaining(transcriptLines[0].text, findRichText: true));
  await tester.dragFrom(tester.getTopLeft(first) + const Offset(40, 12), const Offset(0, -600));
  await ui.until('the page folded', () => page.pixels == page.maxScrollExtent);
  expect(tester.state<ScrollableState>(words).position.pixels, 0, reason: 'the words wait for the page');
  for (var i = 0; i < transcriptLines.length; i++) {
    expect(line(i), findsOneWidget, reason: 'line ${i + 1} shows on the folded page');
  }
  // Another tab, chosen there, starts under them.
  final folded = page.pixels;
  // A tap, as is: a click would scroll the page to bring the tab into view.
  await tester.tap(inPlayer(find.text('Show notes')));
  await ui.until('the show notes', () => find.byType(TranscriptView).evaluate().isEmpty);
  expect(page.pixels, folded, reason: 'the tabs stay pinned');
  await tester.tap(inPlayer(find.text('Transcript')));
  await ui.until('the transcript again', () => line(0).evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.escape);
  await window(const Size(1280, 800));

  // Over the episode's video, C shows the line being said as a caption.
  await play('Written and seen', video: true);
  await ui.nowPlaying();
  final frame = find.byType(WatchFrame);
  await ui.until('the picture', () => frame.evaluate().isNotEmpty);
  Finder caption(int i) => find.descendant(of: frame, matching: find.text(transcriptLines[i].text));
  await ui.until('its transcripts', () => transcripts.available);
  await ui.press(LogicalKeyboardKey.keyC);
  await player.seek(transcriptLines[1].at + const Duration(seconds: 1));
  await ui.until('the caption', () => caption(1).evaluate().isNotEmpty);
  await player.seek(transcriptLines[3].at + const Duration(seconds: 1));
  await ui.until('the next caption', () => caption(3).evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.keyC);
  await ui.until('no captions', () => find.byType(Captions).evaluate().isEmpty);
});
