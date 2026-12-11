// How the words being said light up: the paragraph being said brightening as
// it comes, each word filling in as it's said. The transcript reads along so
// (transcript_view.dart), and a quote's video draws its words the same way,
// a frame at a time (quote_video.dart). No widgets.
import 'dart:math' show max, min;

import 'package:flutter/animation.dart' show Curves;
import 'package:flutter/painting.dart';

import 'theme.dart' as brand;
import 'transcript.dart';

/// A word's light: in a paragraph not being said, still to come in the one
/// being said, and said.
final _rest = brand.snow.withValues(alpha: 0.4);
final _coming = brand.snow.withValues(alpha: 0.62);
const _lit = brand.snow;

/// How long a paragraph takes to come up as it's said, and to go back down.
const paragraphGlow = Duration(milliseconds: 450);

/// Where [t] is being said at [ms] into it: the word, and how far it's filled
/// in, as a fraction past its index; -1 before the first.
double readingAt(Transcript t, int ms) {
  final word = t.wordAt(ms);
  if (word < 0) return -1;
  // Filled over its first third of a second at most, so a long word
  // doesn't crawl.
  final w = t.words[word];
  final fill = ((ms - w.start) / min(max(w.end - w.start, 1), 320)).clamp(0.0, 1.0);
  return word + fill * 0.999;
}

/// The light of each word of [t] from [from] to [to], a paragraph: [at],
/// where it's being said ([readingAt]) when that's in this paragraph; [glow],
/// how far the paragraph has come from resting to being said (or gone back),
/// eased.
TextStyle Function(int word) wordLights(Transcript t, int from, int to, double? at, double glow, WordStyles styles) {
  final timed = t.timing != Timing.none;
  // Said up to here; the word at [now] fills by [fill].
  final now = at == null ? -1 : at.floor();
  final fill = at == null ? 0.0 : Curves.easeOut.transform(at - now);
  final said = at == null
    ? (glow > 0 ? to : from)
    : t.timing == Timing.words
      ? now
      : t.captionOf(now).$2;
  final lit = styles.lit(glow);
  final coming = styles.coming(glow);
  final filling = now >= from && now < to && t.timing == Timing.words ? styles.between(coming, lit, fill) : null;
  return (i) => !timed || glow == 0
    ? styles.rest
    : i < said
      ? lit
      : i == now && filling != null
        ? filling
        : coming;
}

/// Every look a word can have: resting, and those a paragraph eases
/// through, made once per glow step and kept, so runs of words that look
/// alike share one.
final class WordStyles {
  WordStyles(this.base, {required bool untimed})
    : rest = base.copyWith(color: untimed ? _lit : _rest),
      match = base.copyWith(color: _lit, backgroundColor: brand.accentLight.withValues(alpha: 0.28)),
      now = base.copyWith(color: brand.white, backgroundColor: brand.accent),
      selected = base.copyWith(color: brand.white, backgroundColor: brand.accent.withValues(alpha: 0.62)),
      said = base.copyWith(color: _lit);

  final TextStyle base;
  final TextStyle rest;

  /// Words search found, and the match it's on.
  final TextStyle match;
  final TextStyle now;

  /// Words selected: white on an accent wash, however lit their paragraph.
  final TextStyle selected;

  /// Fully lit, whatever the glow.
  final TextStyle said;

  final _lits = <int, TextStyle>{};
  final _comings = <int, TextStyle>{};

  // 64 steps from resting: the eye sees no finer.
  TextStyle lit(double glow) => _lits[(glow * 64).round()] ??= base.copyWith(color: Color.lerp(_rest, _lit, (glow * 64).round() / 64));
  TextStyle coming(double glow) => _comings[(glow * 64).round()] ??= base.copyWith(color: Color.lerp(_rest, _coming, (glow * 64).round() / 64));

  /// The word being said, [fill] of the way from [from] to [to].
  TextStyle between(TextStyle from, TextStyle to, double fill) => base.copyWith(color: Color.lerp(from.color, to.color, fill));
}
