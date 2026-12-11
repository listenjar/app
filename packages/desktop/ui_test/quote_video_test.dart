// A quote as a video: words picked in a feed's transcript go from the share
// sheet as a vertical video made on the device (quote_video.dart): the
// quote's card, its words lighting up as they're said over their own sound,
// and that sound's wave under them too, a line along the foot filling as it
// goes, then listenjar.com. flutter
// test's engine has neither libmpv nor the system's encoders, so a tone
// stands in for the cut sound, and the encoder only looks at what it's
// given.
import 'dart:io' show File;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/quote_video.dart' show cutQuoteSound;
import 'package:desktop/transcript_view.dart' show TranscriptView;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:video_frames/testing.dart';
import 'package:video_frames/video_frames.dart';

import 'env/podcasts.dart' show transcriptLines;
import 'harness/harness.dart';

void main() => uiTest('a quote in a transcript shares as a video, its words lighting up over its sound', (ui) async {
  final player = ui.services.player;
  final tester = ui.tester;

  // The sound libmpv would cut: a tone, as long as it's asked for.
  final cutter = cutQuoteSound;
  ({Uri url, Duration from, Duration to})? cut;
  cutQuoteSound = (url, from, to, token) async {
    cut = (url: url, from: from, to: to);
    final frames = ((to - from).inMicroseconds * 48000 / Duration.microsecondsPerSecond).round();
    final samples = Int16List(frames * 2);
    for (var i = 0; i < frames; i++) {
      samples[2 * i] = samples[2 * i + 1] = (8000 * math.sin(2 * math.pi * 440 * i / 48000)).round();
    }
    return PcmAudio(samples, sampleRate: 48000, channels: 2);
  };
  final encoder = _Encoder();
  final writer = VideoFrames.writerApi;
  VideoFrames.writerApi = encoder;
  // What the system's share menu is handed.
  Map<Object?, Object?>? shared;
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(share, (call) async {
    shared = call.arguments as Map<Object?, Object?>;
    return 'dev.fluttercommunity.plus/share/unavailable';
  });
  addTearDown(() {
    cutQuoteSound = cutter;
    VideoFrames.writerApi = writer;
    messenger.setMockMethodCallHandler(share, null);
  });

  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Written down', transcript: true), CancellationToken());
  final episode = ui.services.library.episodes(show.id).single;
  await player.playEpisode(episode);
  await ui.until('it playing', () => player.playing && !player.loading);
  await ui.nowPlaying();
  Finder inPlayer(Finder finder) => find.descendant(of: find.byType(NowPlaying), matching: finder).hitTestable();
  final tab = inPlayer(find.text('Transcript'));
  await ui.until('the Transcript tab', () => tab.evaluate().isNotEmpty);
  await ui.click(tab);
  // The first two lines, one paragraph, five seconds each.
  final paragraph = find
    .descendant(of: find.byType(TranscriptView), matching: find.textContaining(transcriptLines[0].text, findRichText: true))
    .hitTestable();
  await ui.until('the transcript', () => paragraph.evaluate().isNotEmpty);
  expect(tester.renderObject<RenderParagraph>(paragraph).text.toPlainText(), contains(transcriptLines[1].text));
  await player.pause();
  final size = tester.getSize(paragraph);
  await tester.dragFrom(
    tester.getTopLeft(paragraph) + const Offset(4, 12),
    Offset(size.width + 40, size.height - 24),
    kind: PointerDeviceKind.mouse,
  );
  await ui.until('the pill', () => inPlayer(find.text('Share quote')).evaluate().isNotEmpty);
  await ui.click(inPlayer(find.text('Share quote')));
  final video = find.text('Share as video').hitTestable();
  await ui.until('the sheet', () => video.evaluate().isNotEmpty);
  expect(find.text('0:10'), findsOneWidget, reason: 'the quote’s length, by the button');
  expect(find.text('Story'), findsNothing, reason: 'no pictures to share, only the link or the video');

  await ui.click(video);
  await ui.until('the video shared', () => shared != null);
  await ui.until('the sheet closed', () => find.text('Share…').evaluate().isEmpty);

  // Cut from the episode's sound, from the first word to the end of the last.
  expect(cut?.url, Uri.parse(episode.enclosure!.url));
  expect(cut?.from, Duration.zero);
  expect(cut?.to, const Duration(seconds: 10));

  // Vertical, 30 a second, the ten seconds and two and a half more for the
  // end, each frame at its time.
  final opened = encoder.opened!;
  expect((opened.width, opened.height, opened.frameRate), (1080, 1920, 30.0));
  expect(encoder.frames, hasLength(375));
  expect(encoder.finished, isTrue);
  for (final (n, frame) in encoder.frames.indexed) {
    expect(frame.pts, n * Duration.microsecondsPerSecond ~/ 30);
  }
  ({int pts, double words, double wave, int progress}) at(Duration t) => encoder.frames[t.inMilliseconds * 30 ~/ 1000];

  // Its sound: the tone, then silence under the end, at what the encoders
  // take.
  final audio = opened.audio!;
  expect((audio.sampleRate, audio.channels), (48000, 2));
  final samples = Int16List.sublistView(audio.pcm);
  expect(samples.length, (375 * 48000 / 30).ceil() * 2);
  expect(samples[2 * 12], (8000 * math.sin(2 * math.pi * 440 * 12 / 48000)).round());
  expect(samples.skip(48000 * 2 * 10 + 2).every((s) => s == 0), isTrue, reason: 'silence after the last word');

  // The words light up as they're said: the second line's at five seconds.
  const second = Duration(seconds: 5);
  expect(at(const Duration(seconds: 2)).words, closeTo(at(const Duration(seconds: 4)).words, 0.0005), reason: 'the first line lit');
  expect(at(second + const Duration(seconds: 2)).words, greaterThan(at(const Duration(seconds: 4)).words + 0.005), reason: 'the second lit too');
  // So does the wave under them, bar by bar from the left.
  final waves = [for (final t in [0, 2, 4, 7, 10]) at(Duration(seconds: t)).wave];
  for (var i = 1; i < waves.length; i++) {
    expect(waves[i], greaterThan(waves[i - 1]), reason: 'more of the wave lit at each moment: $waves');
  }
  // The line along the foot passes the middle at half way.
  expect(at(const Duration(seconds: 4)).progress, isNot(_accentLight), reason: 'not half way yet');
  expect(at(const Duration(seconds: 6)).progress, _accentLight, reason: 'past half way');
  // Then the end card, held: no line.
  final end = encoder.frames.last;
  expect(end.progress, isNot(_accentLight));
  expect(end.words, isNot(closeTo(at(second + const Duration(seconds: 2)).words, 0.005)));
  expect(end.wave, lessThan(waves.last / 2), reason: 'no wave on the end card');
  expect(encoder.frames[encoder.frames.length - 10].words, end.words, reason: 'the end card holds');

  // The system's share menu gets the video, an MP4.
  final paths = (shared!['paths']! as List<Object?>).cast<String>();
  expect(paths, hasLength(1));
  expect(paths.single, endsWith('/Listenjar quote.mp4'));
  expect(shared!['mimeTypes'], ['video/mp4']);
  expect(File(paths.single).existsSync(), isTrue);
});

/// The periwinkle that fills the line along the foot, as RGB.
const _accentLight = 0x8F9CFF;

/// An encoder that keeps what it's given: what it was opened with, and of
/// each frame its time, how much of the quote's part of it is lit words
/// (white) and lit wave (periwinkle), and the colour at the middle of the
/// line along the foot.
final class _Encoder extends VideoWriterHostApi {
  ({String path, int width, int height, double frameRate, PcmAudioMessage? audio})? opened;
  final frames = <({int pts, double words, double wave, int progress})>[];
  bool finished = false;

  @override
  Future<bool> openWriter(
    int writerId,
    String path,
    int width,
    int height,
    double frameRate,
    int? bitRate,
    String? audioSourcePath,
    VideoCodec codec,
    PcmAudioMessage? audio,
  ) async {
    opened = (path: path, width: width, height: height, frameRate: frameRate, audio: audio);
    return false;
  }

  @override
  Future<void> addFrame(int writerId, Uint8List rgba, int ptsUs) async {
    final width = opened!.width;
    var white = 0;
    var periwinkle = 0;
    var n = 0;
    for (var y = 300; y < 1600; y += 2) {
      for (var x = 100; x < 980; x += 2) {
        final i = (y * width + x) * 4;
        final (r, b) = (rgba[i], rgba[i + 2]);
        if (r > 200 && b > 200) white++;
        if (r < 180 && b > 200) periwinkle++;
        n++;
      }
    }
    final i = (1842 * width + 540) * 4;
    frames.add((pts: ptsUs, words: white / n, wave: periwinkle / n, progress: rgba[i] << 16 | rgba[i + 1] << 8 | rgba[i + 2]));
  }

  @override
  Future<void> finishWriter(int writerId) async {
    await File(opened!.path).writeAsBytes(const [0]);
    finished = true;
  }

  @override
  Future<void> cancelWriter(int writerId) async {}
}
