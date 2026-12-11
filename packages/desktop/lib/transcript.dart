// An episode's transcript, wherever it comes from: its feed's own
// (`podcast:transcript`: WebVTT, SubRip, Podcasting 2.0 JSON, HTML or plain
// text), YouTube's captions (json3), or on a Mac Apple Podcasts' (TTML, every
// word timed). One shape for all: the words in order, each with its time
// (spread over its line by length where the source times only lines), the
// paragraphs they make (a speaker's turn) and the captions (the source's own
// lines, for subtitles over a video). Where it differs from what plays (ads
// put in as it streams), a list of stretches maps one onto the other. No
// widgets, no IO.
import 'dart:convert';
import 'dart:math' show max;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:xml/xml.dart';

/// A word, at [start] to [end] (milliseconds into the transcript), as written:
/// [text] carries the space before it, if any.
typedef Word = ({int start, int end, String text});

/// A paragraph: the words from [first] to the next paragraph's first, and who
/// says them, when the source knows.
typedef Paragraph = ({int first, String? speaker});

/// How much of a transcript is timed.
enum Timing {
  /// Not at all: it reads, it doesn't follow.
  none,

  /// Line by line; its words' times are spread over their lines.
  lines,

  /// Word by word.
  words,
}

final class Transcript {
  const Transcript({required this.words, required this.paragraphs, required this.captions, required this.timing, this.language});
  final List<Word> words;
  final List<Paragraph> paragraphs;

  /// The first word of each caption, in order; each runs to the next.
  final List<int> captions;
  final Timing timing;
  final String? language;

  bool get isEmpty => words.isEmpty;

  /// The words [paragraph] holds: from its first to the next one's.
  (int, int) range(int paragraph) => (
    paragraphs[paragraph].first,
    paragraph + 1 < paragraphs.length ? paragraphs[paragraph + 1].first : words.length,
  );

  /// The words from [from] to [to] as one text, its first space left off.
  String text(int from, int to) {
    final out = StringBuffer();
    for (var i = from; i < to; i++) {
      out.write(words[i].text);
    }
    return out.toString().trimLeft();
  }

  String paragraphText(int paragraph) {
    final (from, to) = range(paragraph);
    return text(from, to);
  }

  /// The index of the word being said at [ms]: the last that started by
  /// then, or -1 before the first.
  int wordAt(int ms) => _lastAtOrBefore(words.length, (i) => words[i].start, ms);

  /// The paragraph [word] is in.
  int paragraphOf(int word) => _lastAtOrBefore(paragraphs.length, (i) => paragraphs[i].first, word).clamp(0, paragraphs.length - 1);

  /// The caption on screen at [ms]: its first and end word, or null between
  /// captions (more than [_captionHold] after one ended).
  (int, int)? captionAt(int ms) {
    final i = _lastAtOrBefore(captions.length, (i) => words[captions[i]].start, ms);
    if (i < 0) return null;
    final from = captions[i];
    final to = i + 1 < captions.length ? captions[i + 1] : words.length;
    if (ms > words[to - 1].end + _captionHold.inMilliseconds) return null;
    return (from, to);
  }

  static const _captionHold = Duration(seconds: 2);

  /// The caption [word] is in: its first word and end.
  (int, int) captionOf(int word) {
    if (captions.isEmpty) return (word, word + 1);
    final i = _lastAtOrBefore(captions.length, (i) => captions[i], word).clamp(0, captions.length - 1);
    return (captions[i], i + 1 < captions.length ? captions[i + 1] : words.length);
  }

  /// What's kept on the device, as [toJson] writes it: a change to the
  /// parsers bumps it, so each transcript kept is parsed anew.
  static const _version = 4;

  Map<String, Object?> toJson() => {
    'v': _version,
    'timing': timing.name,
    'language': ?language,
    'words': [for (final w in words) [w.start, w.end, w.text]],
    'paragraphs': [for (final p in paragraphs) [p.first, ?p.speaker]],
    'captions': captions,
  };

  static Transcript? fromJson(Object? json) {
    if (json case {'v': _version, 'timing': final String timing, 'words': final List words, 'paragraphs': final List paragraphs, 'captions': final List captions}) {
      return Transcript(
        timing: Timing.values.asNameMap()[timing] ?? Timing.none,
        language: json['language'] as String?,
        words: [for (final w in words.cast<List>()) (start: w[0] as int, end: w[1] as int, text: w[2] as String)],
        paragraphs: [for (final p in paragraphs.cast<List>()) (first: p[0] as int, speaker: p.length > 1 ? p[1] as String? : null)],
        captions: captions.cast<int>(),
      );
    }
    return null;
  }
}

/// The last of [count] items whose [key] is at most [at], or -1.
int _lastAtOrBefore(int count, int Function(int i) key, int at) {
  var lo = 0;
  var hi = count;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (key(mid) <= at) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo - 1;
}

// Search.

/// A match: from word [first] to [last], both in.
typedef Match = ({int first, int last});

/// Where [query] is said, in order, ignoring case: within a paragraph,
/// across its words.
List<Match> search(Transcript t, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return const [];
  final found = <Match>[];
  for (var p = 0; p < t.paragraphs.length; p++) {
    final (from, to) = t.range(p);
    final text = StringBuffer();
    final starts = <int>[];
    for (var i = from; i < to; i++) {
      starts.add(text.length);
      text.write(t.words[i].text.toLowerCase());
    }
    final s = text.toString();
    for (var at = s.indexOf(q); at >= 0; at = s.indexOf(q, at + q.length)) {
      final end = at + q.length - 1;
      final first = _lastAtOrBefore(starts.length, (i) => starts[i], at);
      final last = _lastAtOrBefore(starts.length, (i) => starts[i], end);
      found.add((first: from + first.clamp(0, starts.length - 1), last: from + last.clamp(0, starts.length - 1)));
    }
  }
  return found;
}

// Where what plays differs from the transcript.

/// [length] milliseconds of what plays, from [player], are the transcript's
/// from [reference]. Where no stretch covers what plays (an ad the
/// transcript lacks), the transcript has nothing.
typedef Stretch = ({int player, int reference, int length});

/// The transcript's time for [player], or null where what plays isn't in it.
/// With no stretches, the two are one.
int? referenceAt(List<Stretch>? stretches, int player) {
  if (stretches == null) return player;
  for (final s in stretches) {
    if (player >= s.player && player < s.player + s.length) return s.reference + player - s.player;
  }
  return null;
}

/// What plays at the transcript's [reference]: where the listener goes to
/// hear it.
int playerAt(List<Stretch>? stretches, int reference) {
  if (stretches == null || stretches.isEmpty) return reference;
  Stretch? nearest;
  var distance = 1 << 62;
  for (final s in stretches) {
    if (reference >= s.reference && reference < s.reference + s.length) return s.player + reference - s.reference;
    final d = reference < s.reference ? s.reference - reference : reference - (s.reference + s.length);
    if (d < distance) {
      distance = d;
      nearest = s;
    }
  }
  return nearest!.player + reference - nearest.reference;
}

// Parsing.

/// Parses [body], a transcript of the MIME [type] its source said (sniffed
/// when that's missing or wrong). Null when it isn't one.
Transcript? parseTranscript(String body, {String? type, String? language}) {
  final kind = type?.toLowerCase().split(';').first.trim() ?? '';
  final head = body.trimLeft();
  final sniffed = head.startsWith('WEBVTT')
    ? 'text/vtt'
    : head.startsWith('<tt') || head.startsWith('<?xml') && head.contains('<tt')
    ? 'application/ttml+xml'
    : head.startsWith('{')
    ? 'application/json'
    : _srtTime.hasMatch(head.split('\n').take(3).join('\n'))
    ? 'application/x-subrip'
    : null;
  final Transcript t;
  try {
    t = switch (sniffed ?? kind) {
      'text/vtt' => _vtt(body),
      'application/x-subrip' || 'application/srt' || 'text/srt' || 'text/x-srt' => _srt(body),
      'application/json' when body.contains('"events"') => _json3(body),
      'application/json' => _podcastJson(body),
      'application/ttml+xml' || 'application/xml' || 'text/xml' => _ttml(body),
      'text/html' => _html(body),
      _ when head.startsWith('<') => _html(body),
      _ => _plain(body),
    };
  } on FormatException {
    return null;
  } on XmlException {
    return null;
  } on TypeError {
    return null;
  }
  if (t.isEmpty) return null;
  return Transcript(words: t.words, paragraphs: t.paragraphs, captions: t.captions, timing: t.timing, language: t.language ?? language);
}

/// Builds a transcript line by line, starting paragraphs where a speaker
/// changes or, between sentences, where the talk pauses or runs long.
final class _Build {
  final words = <Word>[];
  final paragraphs = <Paragraph>[];
  final captions = <int>[];
  var _end = 0;
  String? _speaker;

  /// A line from [start] to [end] ms: [text] spread over it, or its own
  /// [timed] words (start ms and text, a space before each but the first).
  void line(int start, int end, String text, {String? speaker, List<(int, String)>? timed, bool breakBefore = false}) {
    final tokens = timed ?? [for (final w in _split(text)) (-1, w)];
    if (tokens.isEmpty) return;
    if (end < start) end = start;
    // Rolling captions overlap: the last word ends where this line starts.
    if (words.lastOrNull case final last? when last.end > start) {
      words.last = (start: last.start, end: last.start > start ? last.start : start, text: last.text);
    }
    final here = paragraphs.isEmpty ? 0 : words.length - paragraphs.last.first;
    final gap = start - _end;
    final ended = words.isNotEmpty && _sentenceEnd.hasMatch(words.last.text);
    // A turn of a word or two that ends no sentence ("No," "that") is a
    // stumble of the one speaking more than a turn: it runs on.
    final fresh = paragraphs.isEmpty ||
      breakBefore && (here >= 3 || ended) ||
      (speaker != null && speaker != _speaker) ||
      here >= 160 ||
      (ended && (gap >= 1500 || here >= 70)) ||
      (!ended && gap >= 2500 && here >= 12);
    if (fresh) paragraphs.add((first: words.length, speaker: speaker));
    if (speaker != null) _speaker = speaker;
    captions.add(words.length);
    if (timed == null) {
      // Spread over the line by length, a character a step.
      final total = tokens.fold<int>(0, (n, t) => n + t.$2.length + 1);
      var at = start;
      for (final (i, (_, w)) in tokens.indexed) {
        final next = i == tokens.length - 1 ? end : at + ((end - start) * (w.length + 1) / total).round();
        words.add((start: at, end: next, text: i == 0 && fresh ? w : ' $w'));
        at = next;
      }
    } else {
      for (final (i, (at, w)) in tokens.indexed) {
        final next = i + 1 < tokens.length ? tokens[i + 1].$1 : end;
        final text = i == 0 ? (fresh ? w.trimLeft() : (w.startsWith(' ') ? w : ' ${w.trimLeft()}')) : w;
        words.add((start: at, end: next < at ? at : next, text: text));
      }
    }
    _end = end;
  }

  Transcript done(Timing timing, {String? language}) =>
    Transcript(words: words, paragraphs: paragraphs, captions: captions, timing: words.isEmpty ? Timing.none : timing, language: language);
}

final _sentenceEnd = RegExp(r'[.?!…。？！]["”’)\]]*$');

Iterable<String> _split(String text) => text.split(_space).where((w) => w.isNotEmpty);

final _space = RegExp(r'\s+');

/// `hh:mm:ss.ttt`, `mm:ss.ttt` or with a comma, as WebVTT and SubRip write.
int? _clock(String s) {
  final m = RegExp(r'^(?:(\d+):)?(\d{1,2}):(\d{1,2})(?:[.,](\d{1,3}))?$').firstMatch(s.trim());
  if (m == null) return null;
  final h = int.parse(m[1] ?? '0');
  final min = int.parse(m[2]!);
  final sec = int.parse(m[3]!);
  final frac = (m[4] ?? '0').padRight(3, '0');
  return ((h * 60 + min) * 60 + sec) * 1000 + int.parse(frac);
}

final _srtTime = RegExp(r'\d{1,2}:\d{2}:\d{2}[,.]\d{1,3}\s*-->\s*\d');
final _arrow = RegExp(r'^\s*(\S+)\s*-->\s*(\S+)');

String _entities(String s) => s.contains('&') ? (html.parseFragment(s).text ?? s) : s;

/// WebVTT: cues, a voice (`<v Name>`) for a speaker, inline timestamps for
/// each word where it has them.
Transcript _vtt(String body) {
  final b = _Build();
  final blocks = body.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n{2,}'));
  var timedWords = false;
  for (final block in blocks.skip(1)) {
    final lines = block.split('\n');
    final at = lines.indexWhere((l) => l.contains('-->'));
    if (at < 0) continue;
    final m = _arrow.firstMatch(lines[at]);
    final start = _clock(m?[1] ?? '');
    final end = _clock(m?[2] ?? '');
    if (start == null || end == null) continue;
    var text = lines.skip(at + 1).join('\n');
    String? speaker;
    if (RegExp(r'<v(?:\.[\w.-]+)?\s+([^>]+)>').firstMatch(text) case final v?) speaker = v[1]!.trim();
    // Karaoke style: `<00:00:01.500>` before each word.
    final stamps = RegExp(r'<(\d[\d:.]*)>').allMatches(text).toList();
    if (stamps.isNotEmpty) {
      final timed = <(int, String)>[];
      var from = start;
      var last = 0;
      for (final s in [...stamps, null]) {
        final chunk = _entities(text.substring(last, s?.start ?? text.length).replaceAll(RegExp(r'<[^>]*>'), ''));
        for (final (i, w) in _split(chunk).indexed) {
          timed.add((from, i == 0 && timed.isEmpty ? w : ' $w'));
        }
        if (s == null) break;
        from = _clock(s[1]!) ?? from;
        last = s.end;
      }
      timedWords = true;
      b.line(start, end, '', speaker: speaker, timed: timed);
      continue;
    }
    text = _entities(text.replaceAll(RegExp(r'<[^>]*>'), ''));
    b.line(start, end, text, speaker: speaker);
  }
  return b.done(timedWords ? Timing.words : Timing.lines);
}

/// SubRip: numbered cues, times with commas.
Transcript _srt(String body) {
  final b = _Build();
  for (final block in body.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split(RegExp(r'\n{2,}'))) {
    final lines = block.trim().split('\n');
    final at = lines.indexWhere((l) => l.contains('-->'));
    if (at < 0) continue;
    final m = _arrow.firstMatch(lines[at]);
    final start = _clock(m?[1] ?? '');
    final end = _clock(m?[2] ?? '');
    if (start == null || end == null) continue;
    b.line(start, end, _entities(lines.skip(at + 1).join(' ').replaceAll(RegExp(r'<[^>]*>'), '')));
  }
  return b.done(Timing.lines);
}

/// Podcasting 2.0's JSON: segments with a speaker, a start, an end and a
/// body, often a word each.
Transcript _podcastJson(String body) {
  final json = jsonDecode(body) as Map<String, Object?>;
  final segments = (json['segments'] as List?)?.cast<Map<String, Object?>>() ?? const [];
  final b = _Build();
  final single = segments.isNotEmpty && segments.where((s) => '${s['body'] ?? ''}'.trim().contains(' ')).length * 4 < segments.length;
  int ms(Object? v) => v is num ? (v * 1000).round() : (v is String ? _clock(v) ?? ((double.tryParse(v) ?? 0) * 1000).round() : 0);
  if (!single) {
    for (final s in segments) {
      b.line(ms(s['startTime']), ms(s['endTime']), '${s['body'] ?? ''}', speaker: s['speaker'] as String?);
    }
    return b.done(Timing.lines);
  }
  // A word a segment: words gathered into lines of a sentence or ~7 s.
  var line = <(int, String)>[];
  var lineEnd = 0;
  String? speaker;
  void flush() {
    if (line.isNotEmpty) b.line(line.first.$1, lineEnd, '', speaker: speaker, timed: line);
    line = [];
  }

  for (final s in segments) {
    final word = '${s['body'] ?? ''}'.trim();
    if (word.isEmpty) continue;
    final who = s['speaker'] as String?;
    final start = ms(s['startTime']);
    if (line.isNotEmpty && (who != speaker || start - line.first.$1 > 7000)) flush();
    speaker = who;
    line.add((start, line.isEmpty ? word : ' $word'));
    lineEnd = ms(s['endTime']);
    if (_sentenceEnd.hasMatch(word) && line.length > 3) flush();
  }
  flush();
  return b.done(Timing.words);
}

/// YouTube's json3: events of segments, each word timed (`tOffsetMs`) in
/// YouTube's own captions. `>>` marks another speaker's turn: a paragraph
/// of its own, without the marks.
Transcript _json3(String body) {
  final json = jsonDecode(body) as Map<String, Object?>;
  final b = _Build();
  var timedWords = false;
  for (final e in ((json['events'] as List?) ?? const []).cast<Map<String, Object?>>()) {
    final segs = (e['segs'] as List?)?.cast<Map<String, Object?>>();
    if (segs == null) continue;
    final start = (e['tStartMs'] as num?)?.toInt() ?? 0;
    final end = start + ((e['dDurationMs'] as num?)?.toInt() ?? 0);
    final texts = [for (final s in segs) (s['utf8'] as String? ?? '')];
    if (texts.join().trim().isEmpty) continue;
    if (segs.length > 1 && segs.skip(1).any((s) => s['tOffsetMs'] != null)) {
      timedWords = true;
      final timed = <(int, String)>[];
      var turn = false;
      void flush(int until) {
        if (timed.isNotEmpty) b.line(timed.first.$1, until, '', timed: [...timed], breakBefore: turn);
        timed.clear();
        turn = false;
      }

      for (final s in segs) {
        var t = (s['utf8'] as String? ?? '').replaceAll('\n', ' ');
        final at = start + ((s['tOffsetMs'] as num?)?.toInt() ?? 0);
        if (t.trimLeft().startsWith('>>')) {
          flush(at);
          turn = true;
          t = t.trimLeft().substring(2);
        }
        if (t.trim().isEmpty) continue;
        timed.add((at, t));
      }
      flush(end);
    } else {
      // Each turn its share of the line's time, by its length.
      final parts = texts.join().replaceAll('\n', ' ').split('>>');
      final total = parts.fold<int>(0, (n, p) => n + p.trim().length);
      var at = start;
      for (final (i, part) in parts.indexed) {
        if (part.trim().isEmpty) continue;
        final until = at + ((end - start) * part.trim().length / max(total, 1)).round();
        b.line(at, until, part, breakBefore: i > 0);
        at = until;
      }
    }
  }
  return b.done(timedWords ? Timing.words : Timing.lines);
}

/// TTML: paragraphs of spans, Apple's with every word timed
/// (`podcasts:unit="word"`) in its sentences (`"sentence"`). Apple's run as
/// long as one speaker does, minutes on end: they break at a sentence once
/// they're long, at a pause sooner.
Transcript _ttml(String body) {
  final doc = XmlDocument.parse(body);
  final root = doc.rootElement;
  final names = <String, String>{
    for (final agent in root.descendantElements.where((e) => e.localName == 'agent'))
      if ((agent.getAttribute('xml:id') ?? agent.getAttribute('id')) case final id?)
        if (agent.childElements.where((e) => e.localName == 'name').firstOrNull?.innerText.trim() case final name? when name.isNotEmpty) id: name,
  };
  final bodyEl = root.descendantElements.where((e) => e.localName == 'body').firstOrNull;
  if (bodyEl == null) return _Build().done(Timing.none);
  final spaced = bodyEl.attributes.where((a) => a.localName == 'spaceBetweenWords').firstOrNull?.value != 'false';
  final words = <Word>[];
  final paragraphs = <Paragraph>[];
  final captions = <int>[];
  var timedWords = false;
  for (final p in bodyEl.descendantElements.where((e) => e.localName == 'p')) {
    final pStart = _ttmlTime(p.getAttribute('begin'));
    final pEnd = _ttmlTime(p.getAttribute('end')) ?? pStart;
    final agent = p.attributes.where((a) => a.localName == 'agent').firstOrNull?.value;
    final speaker = agent == null ? null : names[agent] ?? agent;
    final first = words.length;
    var from = first;
    final wordSpans = p.descendantElements.where((e) => e.localName == 'span' && _unit(e) == 'word').toList();
    if (wordSpans.isNotEmpty) {
      timedWords = true;
      final sentences = p.descendantElements.where((e) => e.localName == 'span' && _unit(e) == 'sentence').toList();
      final groups = sentences.isEmpty ? [wordSpans] : [for (final s in sentences) s.descendantElements.where((e) => e.localName == 'span' && _unit(e) == 'word').toList()];
      for (final group in groups) {
        var lineStart = words.length;
        if (group.isNotEmpty && words.length > from) {
          final said = words.length - from;
          final pause = (_ttmlTime(group.first.getAttribute('begin')) ?? 0) - words.last.end;
          if (said >= 110 || said >= 55 && pause >= 700) {
            paragraphs.add((first: from, speaker: speaker));
            from = words.length;
          }
        }
        for (final w in group) {
          final start = _ttmlTime(w.getAttribute('begin')) ?? pStart ?? 0;
          final end = _ttmlTime(w.getAttribute('end')) ?? start;
          var text = w.innerText;
          // Apple's sentences start without the space their words have.
          if ((spaced || words.length == lineStart) && words.length > from && !text.startsWith(' ')) text = ' $text';
          if (words.length == from) text = text.trimLeft();
          if (text.trim().isEmpty) continue;
          // A caption at each sentence, and again past two lines or 7 s.
          if (words.length == lineStart || _longCaption(words, lineStart, start, text)) {
            captions.add(words.length);
            lineStart = words.length;
          }
          words.add((start: start, end: end, text: text));
        }
      }
    } else if (pStart != null) {
      final text = p.innerText.replaceAll(_space, ' ').trim();
      if (text.isEmpty) continue;
      final b = _Build()..line(pStart, pEnd ?? pStart, text);
      captions.add(words.length);
      for (final w in b.words) {
        words.add((start: w.start, end: w.end, text: words.length == first ? w.text.trimLeft() : (w.text.startsWith(' ') ? w.text : ' ${w.text}')));
      }
    }
    if (words.length > from) paragraphs.add((first: from, speaker: speaker));
  }
  return Transcript(
    words: words,
    paragraphs: paragraphs,
    captions: captions,
    timing: words.isEmpty ? Timing.none : (timedWords ? Timing.words : Timing.lines),
    language: root.getAttribute('xml:lang') ?? root.getAttribute('lang'),
  );
}

String? _unit(XmlElement e) => e.attributes.where((a) => a.localName == 'unit').firstOrNull?.value;

bool _longCaption(List<Word> words, int from, int start, String next) {
  var length = next.length;
  for (var i = from; i < words.length; i++) {
    length += words[i].text.length;
  }
  return length > 84 || start - words[from].start > 7000;
}

/// A TTML time: `12.5`, `12.5s`, `1500ms`, `1:02:31.900`, `00:01:02.5`.
int? _ttmlTime(String? s) {
  if (s == null) return null;
  final v = s.trim();
  if (v.contains(':')) return _clock(v.split(':').length > 3 ? v.substring(0, v.lastIndexOf(':')) : v);
  final m = RegExp(r'^([\d.]+)(h|m|s|ms|f|t)?$').firstMatch(v);
  if (m == null) return null;
  final n = double.tryParse(m[1]!) ?? 0;
  return switch (m[2]) {
    'h' => (n * 3600000).round(),
    'm' => (n * 60000).round(),
    'ms' => n.round(),
    _ => (n * 1000).round(),
  };
}

/// HTML, as Podcasting 2.0 suggests: a `<cite>` speaker, a `<time>`, then
/// a `<p>`; timed by paragraph where it has times, else not at all.
Transcript _html(String body) {
  final b = _Build();
  final fragment = html.parseFragment(body);
  String? speaker;
  int? at;
  final paragraphs = <(int?, String?, String)>[];
  void walk(List<dom.Node> nodes) {
    for (final node in nodes) {
      if (node is! dom.Element) continue;
      switch (node.localName) {
        case 'cite':
          speaker = node.text.trim().replaceFirst(RegExp(r':$'), '');
        case 'time':
          at = _clock(node.text.trim());
        case 'p' || 'li' || 'blockquote':
          final text = node.text.replaceAll(_space, ' ').trim();
          if (text.isNotEmpty) paragraphs.add((at, speaker, text));
          at = null;
        default:
          walk(node.nodes);
      }
    }
  }

  walk(fragment.nodes);
  if (paragraphs.isEmpty) return _plain(fragment.text ?? '');
  final timed = paragraphs.every((p) => p.$1 != null);
  for (final (i, (start, who, text)) in paragraphs.indexed) {
    final from = timed ? start! : 0;
    final to = timed ? (i + 1 < paragraphs.length ? paragraphs[i + 1].$1! : from + text.length * 60) : 0;
    b.line(from, to, text, speaker: who, breakBefore: true);
  }
  return b.done(timed ? Timing.lines : Timing.none);
}

/// Plain text: paragraphs at blank lines, else at each line.
Transcript _plain(String body) {
  final b = _Build();
  final text = body.replaceAll('\r\n', '\n').trim();
  final parts = text.contains('\n\n') ? text.split(RegExp(r'\n\s*\n')) : text.split('\n');
  for (final part in parts) {
    final line = part.replaceAll(_space, ' ').trim();
    if (line.isNotEmpty) b.line(0, 0, line, breakBefore: true);
  }
  return b.done(Timing.none);
}
