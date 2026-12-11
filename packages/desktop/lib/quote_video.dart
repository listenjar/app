// A quote as a vertical video (1080 by 1920), made on the device for
// stories and posts: X, Instagram, Snapchat and the like play an attached
// video in place, where X plays a link's player only for sites it approved.
// It's the quote's card as listenjar.com draws a story's
// (apps/web/og/podcast.tsx), its words lighting up as they're said exactly as
// the transcript lights them (read_along.dart), over the quote's own sound
// from its first word to its last. Under the words, that sound's own wave
// lights up as it's said, as they do; a line along the foot fills as it
// goes, and it ends on listenjar.com. Flutter draws each
// frame offscreen; the system's own encoders make the MP4, H.264 and AAC
// (video_frames), on macOS, iOS and Android; libmpv cuts the sound from
// wherever the episode plays from (clip_sound_mpv.dart). A browser, Windows
// and Linux make none, and the share sheet says so.
import 'dart:async';
import 'dart:io' show Directory, File;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:video_frames/video_frames.dart';

import 'clip_sound_mpv.dart' if (dart.library.js_interop) 'clip_sound_web.dart' as clip_sound;
import 'library.dart';
import 'log.dart';
import 'marks.dart';
import 'net_image.dart';
import 'os.dart';
import 'player.dart';
import 'read_along.dart';
import 'theme.dart' as brand;
import 'transcript.dart';
import 'ui.dart' show formatClock;

final _log = Logger('quote video');

/// A quote as its video says it: its [words], a paragraph of their own,
/// timed from [from], where the first starts in its episode's sound, to
/// [to], where the last ends.
typedef QuoteClip = ({Transcript words, Duration from, Duration to});

/// The longest quote made a video.
const quoteVideoMost = Duration(minutes: 1);

/// A video's size.
const videoSize = Size(1080, 1920);

const _fps = 30;

/// After the last word: the card held, lit, then dimmed away to the bare
/// panel, and the end card brought up on it, each over [_fade].
const _hold = 500;
const _fade = 300;
const _tail = 2500;

/// The longest of a quote's words, at its end: the next one's start ends it.
const _lastWord = 1200;

/// What makes the video's sound; UI tests, which have no libmpv, put a
/// stand-in in its place.
Future<PcmAudio> Function(Uri url, Duration from, Duration to, CancellationToken token) cutQuoteSound = clip_sound.cutSound;

/// Whether this app makes videos at all.
bool get makesVideos => !kIsWeb && (Platform.isMacOS || Platform.isIOS || Platform.isAndroid);

/// Why [clip] can't be a video here, as the share sheet says it; null when
/// it can.
String? quoteVideoRefused(QuoteClip? clip) {
  if (!makesVideos) return 'Videos are made in the Mac, iPhone and Android apps.';
  if (clip == null) return 'This transcript isn’t timed, so its quote can’t be a video.';
  if (clip.to - clip.from > quoteVideoMost) return 'Quotes over a minute can’t be videos.';
  return null;
}

// The words a quote shows, as listenjar.com's quoteWords picks them
// (apps/web/src/lib/quote.ts): no sound tags or fillers, a stumble said once,
// a capital to start, at most 280 characters, cut at a word. Nothing is
// reworded, and each word keeps its time.

final _soundTag = RegExp(r'^\(.*\b(?:music|laugh\w*|applause|inaudible)\b.*\)$|^♪+$', caseSensitive: false);
const _fillers = {'uh', 'um', 'uhm', 'umm', 'erm', 'er', 'ah', 'hmm', 'mm'};
// Said twice on purpose: "he had had enough", "that that", "what it is is".
const _doubles = {'had', 'that', 'is'};
final _notLetter = RegExp(r"[^\p{L}\p{N}']", unicode: true);
String _bare(String word) => word.toLowerCase().replaceAll(_notLetter, '');

/// The longest quote a card sets (listenjar.com's QUOTE_MAX).
const _most = 280;

/// [first] to [last] of [t] as a video says them; [playerTime], where a
/// moment of the transcript is in what plays. Null when [t] isn't timed or
/// nothing's left to say.
QuoteClip? quoteClip(Transcript t, int first, int last, Duration Function(int ms) playerTime) {
  if (t.timing == Timing.none) return null;
  var kept = <int>[];
  var tag = false;
  for (var i = first; i <= last; i++) {
    final text = t.words[i].text.trim();
    if (text.startsWith('[')) tag = true;
    final drop = tag || _soundTag.hasMatch(text) || _fillers.contains(_bare(text));
    if (text.endsWith(']')) tag = false;
    if (!drop && text.isNotEmpty) kept.add(i);
  }
  for (var n = 4; n >= 1; n--) {
    for (var i = 0; i + 2 * n <= kept.length;) {
      final a = [for (final k in kept.sublist(i, i + n)) _bare(t.words[k].text)];
      final b = [for (final k in kept.sublist(i + n, i + 2 * n)) _bare(t.words[k].text)];
      final same = [for (var j = 0; j < n; j++) a[j].isNotEmpty && a[j] == b[j]].every((s) => s);
      if (same && !(n == 1 && _doubles.contains(a.first))) {
        // The second try is the one said through: its words and times.
        kept = [...kept.sublist(0, i), ...kept.sublist(i + n)];
      } else {
        i++;
      }
    }
  }
  if (kept.isEmpty) return null;
  final texts = [for (final k in kept) t.words[k].text.trim()];
  texts[0] = texts[0].substring(0, 1).toUpperCase() + texts[0].substring(1);
  var length = -1;
  for (var j = 0; j < texts.length; j++) {
    if (length + 1 + texts[j].length > _most - 1) {
      kept = kept.sublist(0, math.max(j, 1));
      texts
        ..removeRange(kept.length, texts.length)
        ..last = '${texts.last.replaceFirst(RegExp(r'[,;:.]$'), '')}…';
      break;
    }
    length += 1 + texts[j].length;
  }
  final from = playerTime(t.words[kept.first].start);
  final end = t.words[kept.last];
  final to = playerTime(math.min(end.end, end.start + _lastWord));
  int at(int ms) => (playerTime(ms) - from).inMilliseconds;
  final starts = t.captions.toSet();
  final words = <Word>[];
  final captions = <int>[0];
  for (final (j, k) in kept.indexed) {
    final w = t.words[k];
    words.add((start: at(w.start), end: math.max(at(w.end), at(w.start)), text: j == 0 ? texts[j] : ' ${texts[j]}'));
    if (j > 0) {
      for (var i = kept[j - 1] + 1; i <= k; i++) {
        if (starts.contains(i)) {
          captions.add(j);
          break;
        }
      }
    }
  }
  return (
    words: Transcript(words: words, paragraphs: const [(first: 0, speaker: null)], captions: captions, timing: t.timing),
    from: from,
    to: to > from ? to : from + const Duration(milliseconds: 1),
  );
}

/// Makes [clip]'s video of [episode], in [show], into a file of its own:
/// the last one made goes. [progress] hears how far it's got, from 0 to 1.
Future<File> makeQuoteVideo({
  required PodcastEpisode episode,
  required Podcast? show,
  required QuoteClip clip,
  required Player player,
  required void Function(double done) progress,
  required CancellationToken token,
}) async {
  final watch = Stopwatch()..start();
  final source = await player.soundOf(episode, token, from: clip.from);
  final sound = await cutQuoteSound(source, clip.from, clip.to, token);
  token.throwIfCancelled();
  _log.fine('cut ${clip.to - clip.from} of “${episode.title}” in ${watch.elapsed}');
  progress(0.1);
  final cover = await _picture(episode.cover) ?? await _picture(episode.artwork);
  final card = _Card(
    clip: clip,
    title: episode.title,
    show: switch (show) {
      null => null,
      final show when show.fromYouTube && show.author.isNotEmpty => show.author,
      final show => show.title,
    },
    cover: cover,
    sound: sound,
  );
  final File file;
  final VideoWriter writer;
  try {
    final folder = Directory('${(await getTemporaryDirectory()).path}/quote video');
    if (await folder.exists()) await folder.delete(recursive: true);
    await folder.create(recursive: true);
    file = File('${folder.path}/Listenjar quote.mp4');
    writer = await VideoWriter.create(
      file.path,
      width: videoSize.width.toInt(),
      height: videoSize.height.toInt(),
      frameRate: _fps.toDouble(),
      bitRate: 5000000,
      audio: card.soundtrack,
    );
  } catch (_) {
    card.dispose();
    cover?.dispose();
    rethrow;
  }
  try {
    // One frame drawn while the one before is encoded.
    Future<void>? adding;
    for (var n = 0; n < card.frames; n++) {
      token.throwIfCancelled();
      final rgba = await card.frame(n);
      await adding;
      adding = writer.addFrame(rgba, Duration(microseconds: n * Duration.microsecondsPerSecond ~/ _fps));
      progress(0.1 + 0.88 * (n + 1) / card.frames);
    }
    await adding;
    await writer.finish();
  } catch (_) {
    await writer.cancel();
    rethrow;
  } finally {
    card.dispose();
    cover?.dispose();
  }
  _log.info('made a ${clip.to - clip.from} quote’s video of “${episode.title}” in ${watch.elapsed}');
  progress(1);
  return file;
}

/// Hands [video] to the system's share menu, from where [origin] is.
Future<void> shareVideo(File video, {required String title, Rect? origin}) async {
  await SharePlus.instance.share(ShareParams(
    files: [XFile(video.path, mimeType: 'video/mp4', name: 'Listenjar quote.mp4')],
    title: title,
    subject: title,
    sharePositionOrigin: origin,
  ));
}

/// The picture at [url], whole; null when there's none or it won't come.
Future<ui.Image?> _picture(String? url) async {
  if (url == null) return null;
  final stream = netImage(url).resolve(ImageConfiguration.empty);
  final got = Completer<ui.Image?>();
  final listener = ImageStreamListener(
    (info, _) {
      if (!got.isCompleted) got.complete(info.image.clone());
    },
    onError: (e, _) {
      if (!got.isCompleted) got.complete(null);
    },
  );
  stream.addListener(listener);
  try {
    return await got.future.timeout(const Duration(seconds: 10), onTimeout: () => null);
  } finally {
    stream.removeListener(listener);
  }
}

/// The video's frames: listenjar.com's story card for a quote, at the same
/// measures (podcast.tsx's QuoteStoryCard), then the end card. What doesn't
/// move is drawn once.
final class _Card {
  _Card({required this.clip, required String title, required String? show, required ui.Image? cover, required PcmAudio sound})
    : speech = (clip.to - clip.from).inMilliseconds,
      _sound = sound {
    frames = ((speech + _tail) * _fps / 1000).ceil();
    _styles = _quoteStyles(_words.words.map((w) => w.text).join().trim());
    // The episode, along the foot.
    final textLeft = cover == null ? _left : _left + _coverSize.width + 31.9;
    _title = TextPainter(
      text: TextSpan(text: title, style: _face(31.9, FontWeight.w600, brand.snow, height: 1.25)),
      textDirection: TextDirection.ltr,
      maxLines: 2,
      ellipsis: '…',
    )..layout(maxWidth: _right - textLeft);
    _show = show == null || show.isEmpty
      ? null
      : (TextPainter(
          text: TextSpan(text: show, style: _face(29, FontWeight.w400, brand.snowSoft, height: 1.25)),
          textDirection: TextDirection.ltr,
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: _right - textLeft));
    final textHeight = _title.height + (_show == null ? 0 : 5.8 + _show.height);
    final row = math.max(cover == null ? 0.0 : _coverSize.height, textHeight);
    final rowTop = _bottom - row;
    // When it's said, as a pill.
    _at = TextPainter(
      text: TextSpan(text: formatClock(clip.from), style: _face(33, FontWeight.w600, brand.accentLight, height: 1)),
      textDirection: TextDirection.ltr,
    )..layout();
    // The quote, as large as its length allows and as fits, its lines
    // balanced: the narrowest measure that takes no more lines.
    var styles = _styles;
    late TextPainter quote;
    late double middle;
    for (var size = styles.base.fontSize!;; size *= 0.94) {
      styles = WordStyles(styles.base.copyWith(fontSize: size, letterSpacing: size * -0.03), untimed: false);
      quote = TextPainter(text: _quote(styles, -1), textAlign: TextAlign.center, textDirection: TextDirection.ltr)
        ..layout(maxWidth: _right - _left);
      middle = _pill + _gap + quote.height + _gap + _waveHeight;
      if (middle <= rowTop - _logoBottom - 2 * _gap || size < 30) break;
    }
    final lines = quote.computeLineMetrics().length;
    var (narrow, wide) = (0.4 * (_right - _left), _right - _left);
    for (var i = 0; i < 12; i++) {
      final mid = (narrow + wide) / 2;
      quote.layout(maxWidth: mid);
      if (quote.computeLineMetrics().length > lines) {
        narrow = mid;
      } else {
        wide = mid;
      }
    }
    quote.dispose();
    _styles = styles;
    _measure = wide;
    final middleTop = _logoBottom + (rowTop - _logoBottom - middle) / 2;
    _pillTop = middleTop;
    _quoteTop = middleTop + _pill + _gap;
    _waveTop = _bottom - row - (rowTop - _logoBottom - middle) / 2 - _waveHeight;
    _still = _layer((canvas) {
      _panel(canvas);
      paintInkLogo(canvas, Offset((videoSize.width - logoWidth(54)) / 2, _top), 54);
      _paintPill(canvas);
      if (cover != null) {
        final box = Offset(_left, rowTop + (row - _coverSize.height) / 2) & _coverSize;
        canvas.save();
        canvas.clipRRect(RRect.fromRectAndRadius(box, const Radius.circular(17.4)));
        paintImage(canvas: canvas, rect: box, image: cover, fit: BoxFit.cover, filterQuality: FilterQuality.high);
        canvas.restore();
      }
      final textTop = rowTop + (row - textHeight) / 2;
      _title.paint(canvas, Offset(textLeft, textTop));
      _show?.paint(canvas, Offset(textLeft, textTop + _title.height + 5.8));
    });
    _end = _layer(_paintEnd);
    _bare = _layer(_panel);
    _peaks = _wave(sound);
  }

  final QuoteClip clip;
  QuoteClip get _clip => clip;
  Transcript get _words => _clip.words;

  /// How long the words take, in milliseconds.
  final int speech;
  late final int frames;
  final PcmAudio _sound;

  late WordStyles _styles;
  late final TextPainter _title;
  late final TextPainter? _show;
  late final TextPainter _at;
  late final double _measure;
  late final double _pillTop;
  late final double _quoteTop;
  late final double _waveTop;
  late final ui.Image _still;
  late final ui.Image _end;
  late final ui.Image _bare;
  late final List<double> _peaks;

  // The story card's measures: a paper frame 20 wide, the ink panel's
  // corners 48, inside it 120 above, 80 at the sides and 116 below.
  static const _panelRect = Rect.fromLTWH(20, 20, 1040, 1880);
  static const _left = 100.0;
  static const _right = 980.0;
  static const _top = 140.0;
  static const _bottom = 1784.0;
  static const _logoBottom = _top + 54;
  static const _pill = 69.0;
  static const _gap = 56.0;
  static const _coverSize = Size(243.6, 137.03);
  static const _waveHeight = 96.0;
  static const _barWidth = 8.0;
  static const _barGap = 6.0;

  /// As many bars as fill the column.
  static const _bars = (_right - _left + _barGap) ~/ (_barWidth + _barGap);

  /// The sound, and silence under the end card.
  PcmAudio get soundtrack {
    final total = (frames * clip_sound.clipRate / _fps).ceil() * _sound.channels;
    final samples = Int16List(total)..setAll(0, _sound.samples.take(total));
    return PcmAudio(samples, sampleRate: _sound.sampleRate, channels: _sound.channels);
  }

  /// The app's own face, as its text has it.
  static TextStyle _face(double size, FontWeight weight, Color color, {double? height, double tracking = 0}) =>
    Typography.material2021(platform: defaultTargetPlatform).white.bodyMedium!.copyWith(
      fontSize: size,
      fontWeight: weight,
      color: color,
      height: height,
      letterSpacing: size * tracking,
      decoration: TextDecoration.none,
    );

  /// The quote's type, by its length (listenjar.com's quoteType, scaled as
  /// its story card scales it).
  static WordStyles _quoteStyles(String text) {
    final n = text.length;
    final size = (n <= 70 ? 68 : n <= 120 ? 60 : n <= 170 ? 52 : n <= 230 ? 46 : 41) * 1.75;
    return WordStyles(_face(size, FontWeight.w700, brand.snow, height: 1.14, tracking: -0.03), untimed: false);
  }

  /// The quote in curly quotes, lit as it's said [at] ([readingAt]; -1 for
  /// all of it), the paragraph being said from the first frame.
  TextSpan _quote(WordStyles styles, double at) {
    final words = _words;
    final lights = wordLights(words, 0, words.words.length, at < 0 ? null : at, 1, styles);
    return TextSpan(children: [
      TextSpan(text: '“', style: styles.said),
      for (final (i, w) in words.words.indexed) TextSpan(text: i == 0 ? w.text.trimLeft() : w.text, style: lights(i)),
      TextSpan(text: '”', style: styles.said),
    ]);
  }

  static ui.Image _layer(void Function(Canvas canvas) paint) {
    final recorder = ui.PictureRecorder();
    paint(Canvas(recorder));
    final picture = recorder.endRecording();
    final image = picture.toImageSync(videoSize.width.toInt(), videoSize.height.toInt());
    picture.dispose();
    return image;
  }

  /// Paper, and the ink panel in it with its glows.
  static void _panel(Canvas canvas) {
    canvas.drawRect(Offset.zero & videoSize, Paint()..color = brand.paper);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(_panelRect, const Radius.circular(48)));
    canvas.drawRect(_panelRect, Paint()..color = brand.ink);
    for (final glow in brand.inkGlow) {
      canvas.drawRect(_panelRect, Paint()..shader = glow.createShader(_panelRect));
    }
    canvas.restore();
  }

  static final _play = svgPath('M1 1.6v12.8a1 1 0 0 0 1.5.86l10.9-6.4a1 1 0 0 0 0-1.72L2.5.74A1 1 0 0 0 1 1.6z');

  /// When it's said: a play mark and the time on a periwinkle wash.
  void _paintPill(Canvas canvas) {
    final width = 24 + 21 + 15 + _at.width + 30;
    final box = Rect.fromLTWH((videoSize.width - width) / 2, _pillTop, width, _pill);
    canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(_pill / 2)), Paint()..color = brand.accentLight.withValues(alpha: 0.16));
    canvas.save();
    canvas.translate(box.left + 24, box.top + (_pill - 24) / 2);
    canvas.scale(1.5);
    canvas.drawPath(_play, Paint()..color = brand.accentLight);
    canvas.restore();
    _at.paint(canvas, Offset(box.left + 24 + 21 + 15, box.top + (_pill - _at.height) / 2));
  }

  /// The end: the logo, and where to find it.
  static void _paintEnd(Canvas canvas) {
    _panel(canvas);
    final url = TextPainter(
      text: TextSpan(text: 'listenjar.com', style: _face(64, FontWeight.w700, brand.snow, height: 1.1, tracking: -0.03)),
      textDirection: TextDirection.ltr,
    )..layout();
    final line = TextPainter(
      text: TextSpan(text: 'Podcasts and YouTube, in one app', style: _face(36, FontWeight.w400, brand.snowSoft, height: 1.25)),
      textDirection: TextDirection.ltr,
    )..layout();
    const logo = 96.0;
    final height = logo + 64 + url.height + 18 + line.height;
    final top = (videoSize.height - height) / 2;
    paintInkLogo(canvas, Offset((videoSize.width - logoWidth(logo)) / 2, top), logo);
    url.paint(canvas, Offset((videoSize.width - url.width) / 2, top + logo + 64));
    line.paint(canvas, Offset((videoSize.width - line.width) / 2, top + logo + 64 + url.height + 18));
    url.dispose();
    line.dispose();
  }

  /// The quote's sound as [_bars] bars, first word to last, each as loud
  /// as its slice of it is, from 0 to 1: its loud parts at the top,
  /// whatever it was recorded at.
  static List<double> _wave(PcmAudio sound) {
    final channels = sound.channels;
    final frames = sound.samples.length ~/ channels;
    final rms = <double>[
      for (var b = 0; b < _bars; b++)
        () {
          final (from, to) = (frames * b ~/ _bars * channels, frames * (b + 1) ~/ _bars * channels);
          var sum = 0.0;
          for (var i = from; i < to; i++) {
            sum += sound.samples[i] * sound.samples[i].toDouble();
          }
          return math.sqrt(sum / math.max(to - from, 1));
        }(),
    ];
    final sorted = [...rms.where((r) => r > 0)]..sort();
    final loud = sorted.isEmpty ? 1.0 : math.max(sorted[(sorted.length * 0.95).floor().clamp(0, sorted.length - 1)], 1.0);
    return [for (final r in rms) math.pow((r / loud).clamp(0.0, 1.0), 0.6).toDouble()];
  }

  /// Frame [n], as rows of RGBA.
  Future<Uint8List> frame(int n) async {
    final ms = n * 1000 ~/ _fps;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final card = 1 - Curves.easeIn.transform(((ms - speech - _hold) / _fade).clamp(0.0, 1.0));
    final end = Curves.easeOut.transform(((ms - speech - _hold - _fade) / _fade).clamp(0.0, 1.0));
    if (card < 1) canvas.drawImage(_bare, Offset.zero, Paint());
    if (card > 0) {
      if (card < 1) canvas.saveLayer(Offset.zero & videoSize, Paint()..color = Color.fromRGBO(0, 0, 0, card));
      canvas.drawImage(_still, Offset.zero, Paint());
      final quote = TextPainter(
        text: _quote(_styles, readingAt(_words, ms)),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout(minWidth: _measure, maxWidth: _measure);
      quote.paint(canvas, Offset((videoSize.width - _measure) / 2, _quoteTop));
      quote.dispose();
      _paintWave(canvas, ms);
      _paintProgress(canvas, (ms / math.max(speech, 1)).clamp(0.0, 1.0));
      if (card < 1) canvas.restore();
    }
    if (end > 0) canvas.drawImage(_end, Offset.zero, Paint()..color = Color.fromRGBO(0, 0, 0, end));
    final picture = recorder.endRecording();
    final image = await picture.toImage(videoSize.width.toInt(), videoSize.height.toInt());
    picture.dispose();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return bytes!.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  /// The quote's wave, each bar rising from the foot as loud as its slice
  /// of the sound, lit once it's said ([ms] in), as the words are.
  void _paintWave(Canvas canvas, int ms) {
    const width = _bars * _barWidth + (_bars - 1) * _barGap;
    final left = (videoSize.width - width) / 2;
    final span = speech / _bars;
    for (var b = 0; b < _bars; b++) {
      // Lit over its own slice, a fifth of a second at most.
      final lit = Curves.easeOut.transform(((ms - b * span) / math.min(math.max(span, 1), 200)).clamp(0.0, 1.0));
      final height = math.max(_barWidth, _waveHeight * _peaks[b]);
      final box = Rect.fromLTRB(
        left + b * (_barWidth + _barGap),
        _waveTop + _waveHeight - height,
        left + b * (_barWidth + _barGap) + _barWidth,
        _waveTop + _waveHeight,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(box, const Radius.circular(_barWidth / 2)),
        Paint()..color = Color.lerp(_waveComing, brand.accentLight, lit)!,
      );
    }
  }

  /// A bar not said yet.
  static final _waveComing = brand.snow.withValues(alpha: 0.18);

  /// How far it's got, along the foot.
  void _paintProgress(Canvas canvas, double done) {
    const y = _bottom + (1900 - _bottom) / 2;
    final track = RRect.fromRectAndRadius(const Rect.fromLTRB(_left, y - 3, _right, y + 3), const Radius.circular(3));
    canvas.drawRRect(track, Paint()..color = brand.snow.withValues(alpha: 0.14));
    if (done > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTRB(_left, y - 3, _left + (_right - _left) * done, y + 3), const Radius.circular(3)),
        Paint()..color = brand.accentLight,
      );
    }
  }

  void dispose() {
    _still.dispose();
    _end.dispose();
    _bare.dispose();
    _title.dispose();
    _show?.dispose();
    _at.dispose();
  }
}
