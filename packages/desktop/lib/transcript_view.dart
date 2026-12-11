// The transcript of what plays, to read along (transcripts.dart has it), the
// way Apple Podcasts reads along, in the app's own type: the paragraph being
// said brightening as it comes and dimming as it goes, each word filling in as
// it's said, the page gliding a line at a time under edges that fade, until
// the listener scrolls away, when Follow brings it back. A tap plays from a
// word; search finds a phrase; a menu picks another transcript (another
// language, another source). Dragging across words (a long press, then a
// drag, on a touch screen) selects them whole, white on an accent wash, and a
// pill by them copies them or shares them as a quote (share_sheet.dart). In a tab of Now Playing (now_playing.dart): beside the
// player on a wide window, under it on a narrow one; and captions over a video
// ([Captions]).
import 'dart:async';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart' show ValueListenable, defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton, kTouchSlop;
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'keys.dart';
import 'library.dart';
import 'marks.dart';
import 'menu.dart';
import 'player.dart';
import 'share_sheet.dart';
import 'sleeve.dart' show Glass;
import 'theme.dart' as brand;
import 'transcript.dart';
import 'transcripts.dart';
import 'ui.dart';
import 'youtube.dart' show CaptionsRefused;

/// The transcript of [episode], the one playing, following what plays.
final class TranscriptView extends StatefulWidget {
  const TranscriptView({super.key, required this.episode, this.padding = EdgeInsets.zero, this.size = 21, this.top, this.controller});
  final PodcastEpisode episode;

  /// The words' scroll, when the page around them has a say in it; its own
  /// otherwise.
  final ScrollController? controller;

  /// Around the words, inside the scroll. A paragraph's hover ground reaches
  /// 16 past them on the left, and so does the bar over them.
  final EdgeInsets padding;

  /// The words' size, before the listener's text size.
  final double size;

  /// Leads the bar, beside search and the choice of transcript: the chapter
  /// playing. Without it, the bar names the transcript.
  final Widget? top;

  @override
  State<TranscriptView> createState() => _TranscriptViewState();
}

/// Where the line being said sits while the page follows it: a little above
/// the middle, so what's coming shows under it. Each new line glides there.
const _readingLine = 0.3;
const _glide = Duration(milliseconds: 650);

/// A word's light: in a paragraph not being said, still to come in the one
/// being said, and said.
final _rest = brand.snow.withValues(alpha: 0.4);
final _coming = brand.snow.withValues(alpha: 0.62);
const _lit = brand.snow;

final class _TranscriptViewState extends State<TranscriptView> with SingleTickerProviderStateMixin {
  late final Transcripts _transcripts;
  late final Player _player;
  ScrollController? _own;
  ScrollController get _scroll => widget.controller ?? (_own ??= ScrollController());

  /// The word being said, or -1: before the first, in an ad the transcript
  /// lacks, or with nothing timed.
  final _word = ValueNotifier<int>(-1);

  /// The same and how far into it, as a fraction past the index: what fills
  /// the word in as it's said. -1 with no word.
  final _at = ValueNotifier<double>(-1);

  /// The player's last report, carried forward between reports while it
  /// plays, so a word lights as it's said rather than when the player next
  /// says where it is.
  Duration _base = Duration.zero;
  final _since = Stopwatch();
  StreamSubscription<Duration>? _positions;
  // A method, not a closure: a reload then runs the new one.
  late final Ticker _ticker = createTicker(_tick);
  void _tick(Duration _) => _now();

  /// Where the page was last sent gliding, so a word on the same line
  /// doesn't start it again.
  double? _aimed;

  /// What plays isn't in the transcript: an ad it hasn't.
  bool _gap = false;

  /// The transcript drawn, and each of its paragraph's text by key, to find
  /// a word on screen.
  Transcript? _shown;
  final _keys = <int, GlobalKey>{};

  /// The page follows the word being said until the listener scrolls.
  bool _following = true;

  /// Which way Follow goes from what's in view.
  bool _nowAbove = false;

  // Search.
  bool _searching = false;
  final _query = TextEditingController();
  final _field = FocusNode(debugLabel: 'Transcript search');
  List<Match> _matches = const [];
  Map<int, List<int>> _matchesIn = const {};
  int _match = -1;

  /// What's selected, by word: where the drag began and where it is now. A
  /// click then only clears it.
  ({int anchor, int extent})? _sel;

  /// The first and last word selected.
  (int, int)? get _range => switch (_sel) {
    (:final anchor, :final extent) => (min(anchor, extent), max(anchor, extent)),
    null => null,
  };

  /// A mouse is dragging out a selection.
  bool _dragging = false;

  /// The selection was made by touch: handles show at its ends.
  bool _byTouch = false;

  /// The pill and handles, placed once the words are laid out: bumped after
  /// each frame that moves them.
  final _placed = ValueNotifier<int>(0);
  final _layer = GlobalKey();

  /// Where a press on the words went down, to tell a tap from a drag.
  ({Offset at, Duration when, bool hadSelection, PointerDeviceKind kind})? _down;
  final _clock = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    final s = Services.of(context);
    _transcripts = s.transcripts;
    _player = s.player;
    _transcripts.read();
    _transcripts.addListener(_changed);
    _player.addListener(_playing);
    _positions = _player.positionStream.listen(_position);
    _word.addListener(_wordChanged);
    _position(_player.position);
    _playing();
    // One already here shows at once.
    _shown = _transcripts.transcript;
    _search(_query.text);
    _now();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _word.value >= 0) _reveal(_word.value, animate: false);
    });
  }

  @override
  void dispose() {
    _transcripts.removeListener(_changed);
    _transcripts.done();
    _player.removeListener(_playing);
    unawaited(_positions?.cancel());
    _ticker.dispose();
    _word.dispose();
    _at.dispose();
    _own?.dispose();
    _query.dispose();
    _field.dispose();
    _placed.dispose();
    super.dispose();
  }

  void _position(Duration p) {
    _base = p;
    _since
      ..reset()
      ..start();
    _now();
  }

  /// Ticks a frame at a time only while it plays: paused, the word stays.
  void _playing() {
    final on = _player.playing;
    if (on && !_ticker.isActive) {
      unawaited(_ticker.start());
    } else if (!on && _ticker.isActive) {
      _ticker.stop();
      _position(_player.position);
    }
  }

  void _now() {
    final t = _transcripts.transcript;
    final at = t == null || t.timing == Timing.none ? null : _transcripts.at(Duration(milliseconds: _ms()));
    final gap = t != null && t.timing != Timing.none && at == null;
    if (gap != _gap && mounted) setState(() => _gap = gap);
    final word = at == null ? -1 : t!.wordAt(at);
    _word.value = word;
    if (word < 0) {
      _at.value = -1;
      return;
    }
    // Filled over its first third of a second at most, so a long word
    // doesn't crawl.
    final w = t!.words[word];
    final fill = ((at! - w.start) / min(max(w.end - w.start, 1), 320)).clamp(0.0, 1.0);
    _at.value = word + fill * 0.999;
  }

  int _ms() {
    final ms = _base.inMilliseconds;
    // Never further than the player would have gone by its next report.
    return _player.playing ? ms + (_since.elapsedMilliseconds * _player.speed).round().clamp(0, 400) : ms;
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    if (!identical(_transcripts.transcript, _shown)) {
      _shown = _transcripts.transcript;
      _keys.clear();
      _aimed = null;
      _search(_query.text);
      _now();
      _following = true;
      // Open where it's being said.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _word.value >= 0) _reveal(_word.value, animate: false);
      });
    } else {
      _now();
    }
  }

  void _wordChanged() {
    final word = _word.value;
    if (!_following || word < 0 || _sel != null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _following && _word.value == word) _reveal(word);
    });
  }

  // Finding a word on screen.

  RenderParagraph? _box(int paragraph) {
    RenderParagraph? found;
    void find(RenderObject node) {
      if (found != null) return;
      if (node is RenderParagraph) {
        found = node;
      } else {
        node.visitChildren(find);
      }
    }

    if (_keys[paragraph]?.currentContext?.findRenderObject() case final root?) find(root);
    return switch (found) {
      final box? when box.attached && box.hasSize => box,
      _ => null,
    };
  }

  /// Where each word of [paragraph] starts in its text.
  static List<int> _starts(Transcript t, int paragraph) {
    final (from, to) = t.range(paragraph);
    final starts = <int>[];
    var at = 0;
    for (var i = from; i < to; i++) {
      starts.add(at);
      at += (i == from ? t.words[i].text.trimLeft() : t.words[i].text).length;
    }
    return starts;
  }

  /// [word]'s line in its paragraph's box.
  Rect? _line(Transcript t, RenderParagraph box, int paragraph, int word) {
    final (from, to) = t.range(paragraph);
    final starts = _starts(t, paragraph);
    final i = word - from;
    if (i < 0 || i >= starts.length) return null;
    final end = word + 1 < to ? starts[i + 1] : box.text.toPlainText(includeSemanticsLabels: false).length;
    final boxes = box.getBoxesForSelection(TextSelection(baseOffset: starts[i], extentOffset: end));
    // The last: a word's space can end the line before it.
    return boxes.isEmpty ? null : boxes.last.toRect();
  }

  /// Brings [word]'s line to the reading line: gliding, unless [animate] is
  /// off or motion is reduced.
  void _reveal(int word, {bool animate = true, int tries = 60}) {
    final t = _shown;
    if (t == null || word < 0 || word >= t.words.length || !_scroll.hasClients) return;
    final position = _scroll.position;
    final paragraph = t.paragraphOf(word);
    final box = _box(paragraph);
    final view = position.viewportDimension;
    if (box == null) {
      // Not laid out. With nothing laid out, go where it should be by how far
      // into the words it is; otherwise, a list's length being a guess, a
      // screen at a time toward it from those that are. Look again once
      // there.
      if (tries == 0) return;
      final shown = [for (final MapEntry(:key, :value) in _keys.entries) if (value.currentContext != null) key];
      final to = shown.isEmpty
        ? (position.maxScrollExtent + view) * t.paragraphs[paragraph].first / t.words.length - view * _readingLine
        : position.pixels + (paragraph > shown.reduce(max) ? view : paragraph < shown.reduce(min) ? -view : 0);
      position.jumpTo(to.clamp(position.minScrollExtent, position.maxScrollExtent));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reveal(word, animate: false, tries: tries - 1);
      });
      return;
    }
    final rect = _line(t, box, paragraph, word) ?? Offset.zero & box.size;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return;
    final top = viewport.getOffsetToReveal(box, 0, rect: rect).offset;
    final target = (top - view * _readingLine).clamp(position.minScrollExtent, position.maxScrollExtent);
    if ((target - position.pixels).abs() < 1) return;
    // Already on its way there.
    if (animate && _aimed != null && (target - _aimed!).abs() < 1 && position.isScrollingNotifier.value) return;
    _aimed = target;
    if (animate && !MediaQuery.disableAnimationsOf(context)) {
      unawaited(position.animateTo(target, duration: _glide, curve: Curves.easeInOutCubic));
    } else {
      position.jumpTo(target);
    }
  }

  /// Whether the word being said is above what's in view.
  bool _above() {
    final t = _shown;
    final word = _word.value;
    if (t == null || word < 0 || !_scroll.hasClients) return false;
    final position = _scroll.position;
    final paragraph = t.paragraphOf(word);
    if (_box(paragraph) case final box?) {
      final rect = _line(t, box, paragraph, word) ?? Offset.zero & box.size;
      if (RenderAbstractViewport.maybeOf(box) case final viewport?) {
        return viewport.getOffsetToReveal(box, 0, rect: rect).offset < position.pixels;
      }
    }
    // Not laid out: the ones that are, are around what's in view.
    final shown = [for (final MapEntry(:key, :value) in _keys.entries) if (value.currentContext != null) key];
    if (shown.isNotEmpty) return paragraph < shown.reduce(min);
    final guess = (position.maxScrollExtent + position.viewportDimension) * t.paragraphs[paragraph].first / t.words.length;
    return guess < position.pixels;
  }

  bool _scrolled(UserScrollNotification n) {
    if (n.direction != ScrollDirection.idle && _following) setState(() => _following = false);
    // Where the words are is measured once what scrolled is laid out.
    if (!_following) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (!mounted || _following) return;
          final above = _above();
          if (above != _nowAbove) setState(() => _nowAbove = above);
        })
        ..ensureVisualUpdate();
    }
    return false;
  }

  void _follow() {
    setState(() => _following = true);
    _reveal(_word.value);
  }

  // Playing from a word, and selecting words.

  /// The word under [global], if it's over one of the words laid out. A
  /// word takes the space before it, but past a line's end the pointer is on
  /// that line's last word, not the next line's first. [from], the other end
  /// of a selection being dragged out: dragged on from it, a space between
  /// two words goes with the word before, so the selection stops short of
  /// the next word instead of taking it.
  int? _wordAt(Offset global, {int? from}) {
    final t = _shown;
    if (t == null) return null;
    for (final p in _keys.keys) {
      final box = _box(p);
      if (box == null) continue;
      final local = box.globalToLocal(global);
      // A paragraph's padding around its words counts as its edge.
      if (local.dy < -9 || local.dy > box.size.height + 9) continue;
      final inside = Offset(local.dx.clamp(0, box.size.width), local.dy.clamp(0, max(box.size.height - 1, 0)));
      final text = box.text.toPlainText(includeSemanticsLabels: false);
      if (text.isEmpty) continue;
      final position = box.getPositionForOffset(inside);
      // The character under the pointer: right of a character's middle, or
      // past a line's end, the position is after it.
      final c = (position.affinity == TextAffinity.upstream ? position.offset - 1 : position.offset).clamp(0, text.length - 1);
      final starts = _starts(t, p);
      var i = starts.length - 1;
      while (i > 0 && starts[i] > c) {
        i--;
      }
      if (i > 0) {
        final word = text.substring(starts[i], i + 1 < starts.length ? starts[i + 1] : text.length);
        final letter = starts[i] + word.length - word.trimLeft().length;
        // Its letters on a line below the pointer's: the space before it
        // ends the pointer's line, and the word before it is the one there.
        final below = box.getOffsetForCaret(TextPosition(offset: letter), Rect.zero).dy > box.getOffsetForCaret(position, Rect.zero).dy + 1;
        // On the space before it, dragging on from an earlier word.
        final between = c < letter && from != null && t.range(p).$1 + i > from;
        if (below || between) i--;
      }
      return t.range(p).$1 + i;
    }
    return null;
  }

  void _select(({int anchor, int extent})? sel, {bool byTouch = false}) {
    setState(() {
      _sel = sel;
      _byTouch = byTouch;
    });
    _place();
  }

  /// The selection's lines as last measured, once the words were laid out:
  /// what the pill and handles go by.
  List<Rect> _rects = const [];

  /// Measures the selection once this frame is laid out, and places the pill
  /// and handles by it.
  void _place() {
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        _rects = _selectionRects();
        _placed.value++;
      })
      ..ensureVisualUpdate();
  }

  void _pressed(PointerDownEvent e) {
    if (e.buttons != kPrimaryButton) {
      _down = null;
      return;
    }
    // Shift-click carries the selection to the word clicked.
    if (_sel case (:final anchor, extent: _) when HardwareKeyboard.instance.isShiftPressed && e.kind == PointerDeviceKind.mouse) {
      if (_wordAt(e.position, from: anchor) case final word?) _select((anchor: anchor, extent: word));
      _down = null;
      return;
    }
    _down = (at: e.position, when: _clock.elapsed, hadSelection: _sel != null, kind: e.kind);
  }

  void _moved(PointerMoveEvent e) {
    final down = _down;
    // A finger scrolls; it selects after a long press (_held).
    if (down == null || down.kind == PointerDeviceKind.touch) return;
    if (!_dragging) {
      if ((e.position - down.at).distance <= kTouchSlop) return;
      final word = _wordAt(down.at);
      if (word == null) return;
      _dragging = true;
      _select((anchor: word, extent: word));
    }
    if (_wordAt(e.position, from: _sel!.anchor) case final word? when word != _sel?.extent) {
      _select((anchor: _sel!.anchor, extent: word));
    }
  }

  void _released(PointerUpEvent e) {
    final down = _down;
    _down = null;
    if (_dragging) {
      // The pill shows once the drag ends: built again, not only placed.
      setState(() => _dragging = false);
      _place();
      return;
    }
    if (down == null) return;
    if ((e.position - down.at).distance > kTouchSlop || _clock.elapsed - down.when > const Duration(milliseconds: 500)) return;
    // With words selected, a click only lets them go.
    if (down.hadSelection) {
      _select(null);
      return;
    }
    final t = _shown;
    if (t == null || t.timing == Timing.none) return;
    // Landing on a word's space plays from that word.
    if (_wordAt(e.position) case final word?) _playFrom(t, word);
  }

  void _held(LongPressStartDetails d) {
    if (_wordAt(d.globalPosition) case final word?) {
      unawaited(HapticFeedback.selectionClick());
      _select((anchor: word, extent: word), byTouch: true);
    }
  }

  void _heldMoved(LongPressMoveUpdateDetails d) {
    if (_sel case (:final anchor, :final extent)) {
      if (_wordAt(d.globalPosition, from: anchor) case final word? when word != extent) _select((anchor: anchor, extent: word), byTouch: true);
    }
  }

  /// A handle dragged: [start] moves the selection's first word, else its last.
  void _handleMoved(bool start, Offset global) {
    final range = _range;
    if (range == null) return;
    final (first, last) = range;
    if (_wordAt(global, from: start ? last : first) case final word?) {
      final next = start ? (anchor: last, extent: min(word, last)) : (anchor: first, extent: max(word, first));
      if (next != _sel) _select(next, byTouch: true);
    }
  }

  /// The words selected, as they read.
  String _selectedText() {
    final t = _shown;
    final range = _range;
    if (t == null || range == null) return '';
    final (first, last) = range;
    return [for (var i = first; i <= last; i++) t.words[i].text].join().trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  void _copy() {
    final text = _selectedText();
    if (text.isEmpty) return;
    unawaited(copyText(context, text, 'Copied.'));
    _select(null);
  }

  /// The selection's lines where the layer over the words draws, in order.
  List<Rect> _selectionRects() {
    final t = _shown;
    final range = _range;
    final layer = _layer.currentContext?.findRenderObject() as RenderBox?;
    if (t == null || range == null || layer == null || !layer.hasSize) return const [];
    final (first, last) = range;
    final rects = <Rect>[];
    for (var p = t.paragraphOf(first); p <= t.paragraphOf(last); p++) {
      final box = _box(p);
      if (box == null) continue;
      final (from, to) = t.range(p);
      final starts = _starts(t, p);
      final a = max(first, from) - from;
      final b = min(last, to - 1) - from;
      final text = box.text.toPlainText(includeSemanticsLabels: false);
      final lead = (a == 0 ? t.words[from].text.trimLeft() : t.words[from + a].text);
      final startOffset = starts[a] + (lead.length - lead.trimLeft().length);
      final endOffset = b + 1 < starts.length ? starts[b + 1] : text.length;
      for (final r in box.getBoxesForSelection(TextSelection(baseOffset: startOffset, extentOffset: endOffset))) {
        final rect = r.toRect();
        final topLeft = layer.globalToLocal(box.localToGlobal(rect.topLeft));
        rects.add(topLeft & rect.size);
      }
    }
    return rects;
  }

  void _playFrom(Transcript t, int word) {
    unawaited(() async {
      await _player.seek(_transcripts.playerTime(t.words[word].start));
      if (!_player.playing) await _player.play();
    }());
    _word.value = word;
    _at.value = word.toDouble();
    setState(() => _following = true);
  }

  // Search.

  void _openSearch() {
    setState(() => _searching = true);
    _field.requestFocus();
    _query.selection = TextSelection(baseOffset: 0, extentOffset: _query.text.length);
  }

  void _closeSearch() {
    _query.clear();
    _field.unfocus();
    setState(() {
      _searching = false;
      _search('');
    });
  }

  void _search(String query) {
    final t = _shown;
    _matches = t == null ? const [] : search(t, query);
    final by = <int, List<int>>{};
    for (final (i, m) in _matches.indexed) {
      (by[t!.paragraphOf(m.first)] ??= []).add(i);
    }
    _matchesIn = by;
    // The first at or after what's being said.
    final word = max(_word.value, 0);
    _match = _matches.isEmpty ? -1 : max(0, _matches.indexWhere((m) => m.first >= word));
    if (_match >= 0) _goToMatch();
  }

  void _step(int by) {
    if (_matches.isEmpty) return;
    setState(() => _match = (_match + by) % _matches.length);
    _goToMatch();
  }

  void _goToMatch() {
    _following = false;
    final word = _matches[_match].first;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal(word);
    });
    // Where the words being said are, once it's there.
    unawaited(Future<void>.delayed(_glide + const Duration(milliseconds: 50), () {
      if (!mounted || _following) return;
      final above = _above();
      if (above != _nowAbove) setState(() => _nowAbove = above);
    }));
  }

  // Quotes.

  /// Shares the words selected as a quote: from a YouTube video's captions,
  /// its link names them by their seconds and track, for listenjar.com to read
  /// them back (links.dart); from any other transcript, it is the moment's.
  void _shareQuote() {
    final t = _shown;
    final range = _range;
    if (t == null || range == null) return;
    final (first, last) = range;
    final key = _transcripts.chosen?.key ?? '';
    final track = key.startsWith('youtube:') ? key.split(':').last : null;
    final timed = t.timing != Timing.none;
    final from = timed ? Duration(milliseconds: t.words[first].start) : null;
    final to = timed ? Duration(milliseconds: t.words[last].start) : null;
    final text = _selectedText();
    _select(null);
    unawaited(showShareSheet(
      context,
      widget.episode,
      at: from == null ? null : _transcripts.playerTime(from.inMilliseconds),
      quote: (
        text: text,
        span: from == null || to == null || track == null ? null : (from: from, to: to),
        track: track,
        source: track == null ? null : _transcripts.chosen?.url,
      ),
    ));
  }

  // Drawing.

  @override
  Widget build(BuildContext context) {
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return Keys(
      bindings: [
        (on: SingleActivator(LogicalKeyboardKey.keyF, meta: mac, control: !mac), run: _openSearch, typing: true),
        if (_sel != null) ...[
          (on: SingleActivator(LogicalKeyboardKey.keyC, meta: mac, control: !mac), run: _copy, typing: false),
          (on: const SingleActivator(LogicalKeyboardKey.escape), run: () => _select(null), typing: false),
        ],
      ],
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: EdgeInsets.only(left: max(widget.padding.left - 16, 0), right: widget.padding.right),
          child: SizedBox(height: 56, child: _searching ? _searchBar(context) : _bar(context)),
        ),
        if (_note() case final note?)
          Padding(
            padding: EdgeInsets.fromLTRB(widget.padding.left, 6, widget.padding.right, 0),
            child: note,
          ),
        Expanded(child: _body(context)),
      ]),
    );
  }

  /// What leads ([TranscriptView.top], or the transcript's name), then
  /// search and the choice of transcript.
  Widget _bar(BuildContext context) {
    final tracks = _transcripts.tracks;
    final chosen = _transcripts.chosen;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return Row(children: [
      Expanded(
        child: widget.top ??
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(chosen == null ? '' : _name(chosen), maxLines: 1, overflow: TextOverflow.ellipsis, style: _small(context)),
            ),
          ),
      ),
      if (_shown != null) ...[
        const SizedBox(width: 8),
        _Round(glyph: Glyphs.search, tip: mac ? 'Search (⌘F)' : 'Search (Ctrl+F)', onPressed: _openSearch),
      ],
      if (tracks.length > 1) ...[
        const SizedBox(width: 8),
        Dropdown(
          tone: MenuTone.ink,
          align: MenuAlign.end,
          items: [
            for (final t in tracks)
              MenuEntry(t.label, checked: t.key == chosen?.key, count: t.from, onPressed: () => _transcripts.choose(t)),
          ],
          builder: (context, menu) => _Round(glyph: Glyphs.globe, tip: 'Transcripts', onPressed: menu.toggle, on: menu.isOpen),
        ),
      ],
    ]);
  }

  static String _name(TranscriptTrack t) => '${t.label} · ${t.from}';

  TextStyle _small(BuildContext context) =>
    Theme.of(context).textTheme.labelLarge!.copyWith(color: brand.snowSoft, fontSize: 13, fontWeight: FontWeight.w600);

  Widget _icon(Glyph glyph, String tip, VoidCallback? onPressed, {double size = 22}) => IconButton(
    tooltip: tip,
    onPressed: onPressed,
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(foregroundColor: brand.snow, disabledForegroundColor: brand.inkLine, hoverColor: brand.inkTile),
    icon: GlyphIcon(glyph, size: size),
  );

  Widget _searchBar(BuildContext context) {
    final text = Theme.of(context).textTheme.bodyMedium!.copyWith(height: 1.2);
    final count = _query.text.trim().isEmpty
      ? ''
      : _matches.isEmpty
        ? 'None'
        : '${_match + 1} of ${_matches.length}';
    return Row(children: [
      Expanded(
        child: Container(
          height: 40,
          padding: const EdgeInsets.only(left: 12, right: 12),
          decoration: ShapeDecoration(
            color: brand.inkTile,
            shape: StadiumBorder(side: BorderSide(color: brand.accentLight.withValues(alpha: 0.7), width: 1.5)),
          ),
          child: Row(children: [
            const GlyphIcon(Glyphs.search, size: 18, color: brand.accentLight),
            const SizedBox(width: 8),
            Expanded(
              child: Keys(
                focus: _field,
                bindings: [
                  (on: const SingleActivator(LogicalKeyboardKey.escape), run: _closeSearch, typing: true),
                  (on: const SingleActivator(LogicalKeyboardKey.enter), run: () => _step(1), typing: true),
                  (on: const SingleActivator(LogicalKeyboardKey.enter, shift: true), run: () => _step(-1), typing: true),
                ],
                child: TextField(
                  controller: _query,
                  focusNode: _field,
                  autocorrect: false,
                  textInputAction: TextInputAction.search,
                  onChanged: (q) => setState(() => _search(q)),
                  onSubmitted: (_) {
                    _step(1);
                    _field.requestFocus();
                  },
                  style: text.copyWith(color: brand.snow),
                  cursorColor: brand.accentLight,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: 'Search the transcript',
                    hintMaxLines: 1,
                    hintStyle: text.copyWith(color: brand.snowSoft),
                  ),
                ),
              ),
            ),
            Text(count, style: text.copyWith(color: brand.snowSoft, fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()])),
          ]),
        ),
      ),
      const SizedBox(width: 4),
      _icon(Glyphs.chevronUp, 'Previous (Shift+Return)', _matches.isEmpty ? null : () => _step(-1)),
      _icon(Glyphs.chevronDown, 'Next (Return)', _matches.isEmpty ? null : () => _step(1)),
      _icon(Glyphs.close, 'Done (Esc)', _closeSearch, size: 20),
    ]);
  }

  /// A line under the bar, when the transcript doesn't simply follow.
  Widget? _note() {
    final t = _shown;
    if (t == null) return null;
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.snowFaint, fontSize: 12.5);
    if (t.timing == Timing.none) return Text('This transcript isn’t timed, so it can’t follow along.', style: style);
    if (_gap) return Text('This part isn’t in the transcript, likely an ad.', style: style);
    return null;
  }

  Widget _body(BuildContext context) {
    final t = _shown;
    final text = Theme.of(context).textTheme;
    if (t == null) {
      final failed = _transcripts.error != null && !_transcripts.fetching;
      final none = !_transcripts.looking && _transcripts.chosen == null;
      if (failed || none) {
        return Padding(
          padding: EdgeInsets.fromLTRB(widget.padding.left, 16, widget.padding.right, 24),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              none ? 'This episode has no transcript.' : _why(_transcripts.error),
              style: text.bodyMedium!.copyWith(color: brand.snowSoft),
            ),
            if (failed) ...[
              const SizedBox(height: 12),
              OutlinedButton(
                onPressed: _transcripts.retry,
                style: OutlinedButton.styleFrom(foregroundColor: brand.snow, side: const BorderSide(color: brand.inkLine)),
                child: const Text('Try again'),
              ),
            ],
          ]),
        );
      }
      return const Center(child: SizedBox.square(dimension: 22, child: CircularProgressIndicator(strokeWidth: 2, color: brand.snowSoft)));
    }
    final base = text.bodyLarge!.copyWith(fontSize: widget.size, height: 1.42, fontWeight: FontWeight.w600, letterSpacing: -0.2);
    final styles = _Styles(base, untimed: t.timing == Timing.none);
    final chosen = _transcripts.chosen;
    return Stack(key: _layer, children: [
      NotificationListener<ScrollUpdateNotification>(
        onNotification: (_) {
          if (_sel != null) _place();
          return false;
        },
        child: NotificationListener<UserScrollNotification>(
          onNotification: _scrolled,
          child: EdgeFade(
            top: 56,
            // No scrollbar: one would flash with every line it glides to.
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
              child: Listener(
                onPointerDown: _pressed,
                onPointerMove: _moved,
                onPointerUp: _released,
                onPointerCancel: (_) {
                  _down = null;
                  _dragging = false;
                },
                child: GestureDetector(
                  supportedDevices: const {PointerDeviceKind.touch, PointerDeviceKind.stylus},
                  onLongPressStart: _held,
                  onLongPressMoveUpdate: _heldMoved,
                  child: MouseRegion(
                    cursor: _dragging ? SystemMouseCursors.text : MouseCursor.defer,
                    child: ListView.builder(
                      controller: _scroll,
                      padding: EdgeInsets.fromLTRB(max(widget.padding.left - 16, 0), 24, widget.padding.right, widget.padding.bottom + 120),
                      itemCount: t.paragraphs.length + 1,
                      itemBuilder: (context, p) => p == t.paragraphs.length
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
                            child: Text(chosen == null || widget.top == null ? '' : 'Transcript: ${_name(chosen)}', style: _small(context).copyWith(color: brand.snowFaint)),
                          )
                        : _Paragraph(
                            index: p,
                            transcript: t,
                            at: _at,
                            timed: t.timing != Timing.none,
                            measure: widget.size * 30,
                            words: (context, at, glow) => _words(t, p, at, glow, styles),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      if (!_following && _word.value >= 0 && _sel == null)
        Positioned(
          left: 0,
          right: 0,
          bottom: widget.padding.bottom + 16,
          child: Center(child: _followButton(context)),
        ),
      if (_sel != null && !_dragging)
        Positioned.fill(
          child: ValueListenableBuilder<int>(
            valueListenable: _placed,
            builder: (context, _, _) => _selectionLayer(context),
          ),
        ),
    ]);
  }

  /// Over the words: the pill by the selection, and on a touch screen its
  /// handles.
  Widget _selectionLayer(BuildContext context) {
    final rects = _rects;
    return LayoutBuilder(builder: (context, box) {
      final size = box.biggest;
      final visible = rects.where((r) => r.bottom > 0 && r.top < size.height).toList();
      // Above the first line, else under the last, else at the foot.
      const pillHeight = 44.0;
      final first = visible.firstOrNull;
      final last = visible.lastOrNull;
      final double top = switch ((first, last)) {
        (final f?, _) when f.top - pillHeight - 10 > 56 => f.top - pillHeight - 10,
        (_, final l?) when l.bottom + 10 + pillHeight < size.height - 16 => l.bottom + 10,
        _ => size.height - widget.padding.bottom - pillHeight - 16,
      };
      final double centre = first == null ? size.width / 2 : ((first.left + (last ?? first).right) / 2).clamp(130.0, max(size.width - 130, 130.0)).toDouble();
      return Stack(clipBehavior: Clip.none, children: [
        if (_byTouch && rects.isNotEmpty) ...[
          _handle(rects.first.bottomLeft, start: true, height: rects.first.height),
          _handle(rects.last.bottomRight, start: false, height: rects.last.height),
        ],
        Positioned(
          top: top,
          left: centre,
          child: FractionalTranslation(translation: const Offset(-0.5, 0), child: _pill(context)),
        ),
      ]);
    });
  }

  /// A selection's end on a touch screen, to drag: a stem down the line and
  /// a round grip under it, in a 44-point target.
  Widget _handle(Offset foot, {required bool start, required double height}) => Positioned(
    left: foot.dx - 22,
    top: foot.dy - height,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanUpdate: (d) => _handleMoved(start, d.globalPosition - Offset(0, height / 2)),
      child: SizedBox(
        width: 44,
        height: height + 30,
        child: CustomPaint(painter: _HandlePainter(stem: height)),
      ),
    ),
  );

  /// Share quote and Copy, on glass by the words selected. A quote too long
  /// for a card (share_sheet.dart) still copies.
  Widget _pill(BuildContext context) {
    final text = _selectedText();
    final long = quoteTooLong(text);
    final label = Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600);
    Widget action(String title, VoidCallback? onPressed, {Glyph? glyph}) => TextButton(
      onPressed: onPressed,
      style: TextButton.styleFrom(
        foregroundColor: brand.snow,
        disabledForegroundColor: brand.snowSoft,
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 14),
        shape: const StadiumBorder(),
        textStyle: label,
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (glyph != null) ...[GlyphIcon(glyph, size: 17), const SizedBox(width: 6)],
        Text(title),
      ]),
    );
    return SizedBox(
      height: 44,
      child: Stack(children: [
        const Positioned.fill(child: Glass(tint: brand.glassDark, shape: StadiumBorder())),
        Row(mainAxisSize: MainAxisSize.min, children: [
          if (long)
            action('Too long to share', null)
          else
            action('Share quote', _shareQuote, glyph: Glyphs.share),
          Container(width: 1, height: 20, color: brand.inkLine),
          action('Copy', _copy, glyph: Glyphs.copy),
        ]),
      ]),
    );
  }

  Widget _followButton(BuildContext context) => SizedBox(
    height: 44,
    child: Stack(children: [
      const Positioned.fill(child: Glass(tint: brand.glassDark, shape: StadiumBorder())),
      TextButton(
        onPressed: _follow,
        style: TextButton.styleFrom(
          foregroundColor: brand.snow,
          minimumSize: const Size(0, 44),
          padding: const EdgeInsets.only(left: 14, right: 18),
          shape: const StadiumBorder(),
          textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          GlyphIcon(_nowAbove ? Glyphs.arrowUp : Glyphs.arrowDown, size: 18),
          const SizedBox(width: 6),
          const Text('Follow'),
        ]),
      ),
    ]),
  );

  /// Paragraph [p]'s words, a tap on one playing from it. [at], the word
  /// being said and how far into it, when it's this paragraph's; [glow], how
  /// far it's come from resting to being said (or gone back).
  Widget _words(Transcript t, int p, double? at, double glow, _Styles styles) {
    final (from, to) = t.range(p);
    final timed = t.timing != Timing.none;
    // Which match each word is in, if any.
    final inMatch = List<int>.filled(to - from, -1);
    for (final m in _matchesIn[p] ?? const <int>[]) {
      final match = _matches[m];
      for (var i = match.first; i <= match.last && i < to; i++) {
        inMatch[i - from] = m;
      }
    }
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
    final (selFirst, selLast) = _range ?? (-1, -2);
    final filling = now >= from && now < to && t.timing == Timing.words ? styles.between(coming, lit, fill) : null;
    final spans = <InlineSpan>[];
    final run = StringBuffer();
    TextStyle? runStyle;
    void put(String s, TextStyle style) {
      if (s.isEmpty) return;
      if (!identical(style, runStyle)) {
        if (run.isNotEmpty) spans.add(TextSpan(text: run.toString(), style: runStyle));
        run.clear();
        runStyle = style;
      }
      run.write(s);
    }

    for (var i = from; i < to; i++) {
      final m = inMatch[i - from];
      final light = !timed || glow == 0
        ? styles.rest
        : i < said
          ? lit
          : i == now && filling != null
            ? filling
            : coming;
      final selected = i >= selFirst && i <= selLast;
      final mark = selected ? styles.selected : m < 0 ? null : (m == _match ? styles.now : styles.match);
      final word = i == from ? t.words[i].text.trimLeft() : t.words[i].text;
      final body = word.trimLeft();
      // The space before a word is marked only inside a match or selection.
      final joined = selected ? i > selFirst : m >= 0 && i > from && inMatch[i - from - 1] == m;
      put(word.substring(0, word.length - body.length), joined ? mark! : light);
      put(body, mark ?? light);
    }
    if (run.isNotEmpty) spans.add(TextSpan(text: run.toString(), style: runStyle));
    final key = _keys[p] ??= GlobalKey();
    return MouseRegion(
      cursor: timed ? SystemMouseCursors.click : SystemMouseCursors.text,
      child: Text.rich(key: key, TextSpan(children: spans)),
    );
  }

  /// What went wrong, as the listener can act on it.
  static String _why(Object? error) => switch (error) {
    CaptionsRefused() => 'YouTube is turning away caption requests from this network for now. Try again later, or on another network.',
    FormatException() => 'Listenjar can’t read this transcript.',
    _ => 'The transcript didn’t load. Check your connection and try again.',
  };

}

/// A round button over the transcript, as Apple's: a faint disc, the glyph
/// in snow; [on] while what it opens is open.
final class _Round extends StatelessWidget {
  const _Round({required this.glyph, required this.tip, required this.onPressed, this.on = false});
  final Glyph glyph;
  final String tip;
  final VoidCallback onPressed;
  final bool on;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tip,
    onPressed: onPressed,
    // As large as a finger needs.
    constraints: const BoxConstraints.tightFor(width: 44, height: 44),
    padding: EdgeInsets.zero,
    style: IconButton.styleFrom(
      foregroundColor: brand.snow,
      backgroundColor: brand.snow.withValues(alpha: on ? 0.18 : 0.08),
      hoverColor: brand.snow.withValues(alpha: 0.08),
    ),
    icon: GlyphIcon(glyph, size: 19),
  );
}

/// One paragraph, which builds again only while it's the one being said and
/// as it stops being: its light eases up as the words reach it and back down
/// as they leave, and a pointer over it lays a faint ground under it, the
/// sign that a click plays from there.
final class _Paragraph extends StatefulWidget {
  const _Paragraph({
    required this.index,
    required this.transcript,
    required this.at,
    required this.timed,
    required this.measure,
    required this.words,
  });
  final int index;
  final Transcript transcript;
  final ValueListenable<double> at;
  final bool timed;
  final double measure;
  final Widget Function(BuildContext context, double? at, double glow) words;

  @override
  State<_Paragraph> createState() => _ParagraphState();
}

final class _ParagraphState extends State<_Paragraph> with SingleTickerProviderStateMixin {
  late final _glow = AnimationController(vsync: this, duration: const Duration(milliseconds: 450));
  bool _current = false;
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    _current = _isCurrent;
    _glow.value = _current ? 1 : 0;
    widget.at.addListener(_changed);
    _glow.addListener(_changed);
  }

  @override
  void didUpdateWidget(_Paragraph old) {
    super.didUpdateWidget(old);
    if (!identical(old.at, widget.at)) {
      old.at.removeListener(_changed);
      widget.at.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.at.removeListener(_changed);
    _glow.dispose();
    super.dispose();
  }

  bool get _isCurrent {
    final at = widget.at.value;
    return at >= 0 && widget.transcript.paragraphOf(at.floor()) == widget.index;
  }

  void _changed() {
    final now = _isCurrent;
    if (now != _current) {
      _current = now;
      final still = MediaQuery.disableAnimationsOf(context);
      if (still) {
        _glow.value = now ? 1 : 0;
      } else if (now) {
        unawaited(_glow.forward());
      } else {
        unawaited(_glow.reverse());
      }
    }
    if (_current || _glow.isAnimating) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final glow = Curves.easeInOut.transform(_glow.value);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.measure + 32),
        child: MouseRegion(
          onEnter: widget.timed ? (_) => setState(() => _hover = true) : null,
          onExit: widget.timed ? (_) => setState(() => _hover = false) : null,
          child: AnimatedContainer(
            duration: brand.quick,
            curve: Curves.easeOut,
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            decoration: BoxDecoration(
              color: brand.snow.withValues(alpha: _hover ? 0.07 : 0),
              borderRadius: BorderRadius.circular(14),
            ),
            child: widget.words(context, _current ? widget.at.value : null, glow),
          ),
        ),
      ),
    );
  }
}

/// Fades what scrolls under the top and bottom edges out, rather than
/// cutting it off.
final class EdgeFade extends StatelessWidget {
  const EdgeFade({super.key, required this.child, this.top = 28, this.bottom = 72});
  final Widget child;
  final double top;
  final double bottom;

  @override
  Widget build(BuildContext context) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (rect) {
      final h = max(rect.height, 1.0);
      final a = (top / h).clamp(0.0, 0.5);
      final b = (1 - bottom / h).clamp(0.5, 1.0);
      return LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Color(0x00FFFFFF), Color(0xFFFFFFFF), Color(0xFFFFFFFF), Color(0x00FFFFFF)],
        stops: [0, a, b, 1],
      ).createShader(rect);
    },
    child: child,
  );
}

/// Every look a word can have: resting, and those a paragraph eases
/// through, made once per [glow] step and kept, so runs of words that look
/// alike share one.
final class _Styles {
  _Styles(this.base, {required bool untimed})
    : rest = base.copyWith(color: untimed ? _lit : _rest),
      match = base.copyWith(color: _lit, backgroundColor: brand.accentLight.withValues(alpha: 0.28)),
      now = base.copyWith(color: brand.white, backgroundColor: brand.accent),
      selected = base.copyWith(color: brand.white, backgroundColor: brand.accent.withValues(alpha: 0.62));

  final TextStyle base;
  final TextStyle rest;
  final TextStyle match;
  final TextStyle now;

  /// Words selected: white on an accent wash, however lit their paragraph.
  final TextStyle selected;

  final _lits = <int, TextStyle>{};
  final _comings = <int, TextStyle>{};

  // 64 steps from resting: the eye sees no finer.
  TextStyle lit(double glow) => _lits[(glow * 64).round()] ??= base.copyWith(color: Color.lerp(_rest, _lit, (glow * 64).round() / 64));
  TextStyle coming(double glow) => _comings[(glow * 64).round()] ??= base.copyWith(color: Color.lerp(_rest, _coming, (glow * 64).round() / 64));

  /// The word being said, [fill] of the way from [from] to [to].
  TextStyle between(TextStyle from, TextStyle to, double fill) => base.copyWith(color: Color.lerp(from.color, to.color, fill));
}

/// The caption being said, over a video's picture: its words on a dark
/// ground, centred near the bottom. Nothing between captions or while
/// nothing's chosen.
final class Captions extends StatefulWidget {
  const Captions({super.key, this.size = 18, this.bottom = 16});
  final double size;
  final double bottom;

  @override
  State<Captions> createState() => _CaptionsState();
}

final class _CaptionsState extends State<Captions> {
  late final Transcripts _transcripts;
  late final Player _player;
  StreamSubscription<Duration>? _positions;
  (int, int)? _shown;

  @override
  void initState() {
    super.initState();
    final s = Services.of(context);
    _transcripts = s.transcripts;
    _player = s.player;
    _transcripts.read();
    _transcripts.addListener(_update);
    _positions = _player.positionStream.listen((_) => _update());
    _update();
  }

  @override
  void dispose() {
    _transcripts.removeListener(_update);
    _transcripts.done();
    unawaited(_positions?.cancel());
    super.dispose();
  }

  void _update() {
    final t = _transcripts.transcript;
    final at = t == null || t.timing == Timing.none ? null : _transcripts.at(_player.position);
    final caption = at == null ? null : t!.captionAt(at);
    if (caption != _shown && mounted) setState(() => _shown = caption);
  }

  @override
  Widget build(BuildContext context) {
    final t = _transcripts.transcript;
    final caption = _shown;
    if (t == null || caption == null) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.bodyLarge!.copyWith(
      color: brand.white,
      fontSize: widget.size,
      height: 1.3,
      fontWeight: FontWeight.w600,
    );
    return IgnorePointer(
      // Up out of the controls' way while they show.
      child: AnimatedPadding(
        duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : brand.quick,
        curve: brand.easeOutExpo,
        padding: EdgeInsets.fromLTRB(24, 0, 24, widget.bottom),
        child: Align(
          alignment: Alignment.bottomCenter,
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0xB8000000), borderRadius: BorderRadius.circular(8)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Text(t.text(caption.$1, caption.$2), textAlign: TextAlign.center, maxLines: 3, overflow: TextOverflow.ellipsis, style: style),
            ),
          ),
        ),
      ),
    );
  }
}

/// A selection handle: the stem down the selected line, and a grip under it.
final class _HandlePainter extends CustomPainter {
  const _HandlePainter({required this.stem});
  final double stem;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = brand.accentLight;
    final x = size.width / 2;
    canvas
      ..drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x - 1, 0, 2, stem), const Radius.circular(1)), paint)
      ..drawCircle(Offset(x, stem + 7), 7, paint);
  }

  @override
  bool shouldRepaint(_HandlePainter old) => old.stem != stem;
}
