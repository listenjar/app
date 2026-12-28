// Listen Now: one card for each show the listener is in the middle of, what
// they'd play next of it, then what's new from the shows they follow, each
// episode there until it's played, with how far they are in it. A series
// they go through in order keeps its card with the next part until it's
// done, however old it is; a half-heard episode of any other show leaves two
// weeks after they last played it. Nothing they only looked at or played
// from search is here. Before they follow anything, it shows how to start.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'free_plan.dart';
import 'library.dart';
import 'marks.dart';
import 'menu.dart';
import 'patch_notice.dart';
import 'shell.dart';
import 'theme.dart' as brand;
import 'ui.dart';

final class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.podcasts]),
      builder: (context, _) {
        final library = s.library;
        final cards = library.continueListening();
        // A video in several shows is there once.
        final videos = <String>{};
        final latest = [
          for (final e in library.latest())
            if (switch (e.sourceUrl) { null => true, final url => videos.add(url) }) e,
        ];
        final following = library.podcasts.isNotEmpty;
        return RefreshIndicator(
          color: p.link,
          onRefresh: () => s.podcasts.refreshAll(force: true),
          child: PageBody(
            // As many as there are, so built as they scroll into view.
            rows: !following || latest.isEmpty
              ? null
              : sliverRowsPanel(
                  count: latest.length,
                  indexOf: (key) => switch (key) {
                    ValueKey<int>(value: final id) => switch (latest.indexWhere((e) => e.id == id)) {
                      -1 => null,
                      final i => i,
                    },
                    _ => null,
                  },
                  row: (context, i) => EpisodeRow(key: ValueKey(latest[i].id), episode: latest[i], withShow: true),
                ),
            children: [
              pageTitle(context, 'Listen Now', actions: [
                if (following) _RefreshButton(refreshing: s.podcasts.refreshingAll, onPressed: () => s.podcasts.refreshAll(force: true)),
              ]),
              const UpdateNotice(padding: EdgeInsets.only(top: 12)),
              if (!following) ...[
                const SizedBox(height: 16),
                const _Welcome(),
              ],
              if (cards.isNotEmpty) _ContinueListening(cards: cards),
              if (following) ...[
                sectionHeading(
                  context,
                  'New episodes',
                  // The cards' row leaves room under it for their shadow.
                  top: cards.isEmpty ? 20 : 16,
                  action: latest.length > 1
                    ? TextButton(
                        style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                        onPressed: () => unawaited(queueEpisodes(context, [
                          for (final e in latest)
                            if (!s.player.holds(e)) e,
                        ].take(20).toList())),
                        child: const Text('Add all to Up Next'),
                      )
                    : null,
                ),
                if (latest.isEmpty)
                  Text(
                    s.podcasts.refreshingAll ? 'Checking your shows for new episodes…' : 'You’re all caught up.',
                    style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft),
                  ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Continue listening: a row of cards that scrolls sideways, one row tall
/// however many there are. With a pointer, arrows beside the heading page
/// through it while some of it is out of sight.
final class _ContinueListening extends StatefulWidget {
  const _ContinueListening({required this.cards});
  final List<ContinueCard> cards;

  @override
  State<_ContinueListening> createState() => _ContinueListeningState();
}

final class _ContinueListeningState extends State<_ContinueListening> {
  final _scroll = ScrollController();
  var _before = false;
  var _after = false;

  /// From one card's start to the next's.
  var _step = 312.0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_measure);
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Whether cards are out of sight before or after those shown.
  void _measure() {
    if (!_scroll.hasClients) return;
    final at = _scroll.position;
    final before = at.pixels > 1;
    final after = at.pixels < at.maxScrollExtent - 1;
    if (before == _before && after == _after) return;
    setState(() {
      _before = before;
      _after = after;
    });
  }

  /// Scrolls that way by as many whole cards as are in sight, so the first
  /// card shown starts at the row's edge.
  void _page(int direction) {
    final at = _scroll.position;
    final shown = math.max(1, ((at.viewportDimension + _gap) / _step).floor());
    final first = (at.pixels / _step).round();
    final to = ((first + direction * shown) * _step).clamp(0.0, at.maxScrollExtent);
    if (MediaQuery.disableAnimationsOf(context)) return _scroll.jumpTo(to);
    unawaited(_scroll.animateTo(to, duration: brand.flightSpeed, curve: brand.easeOutExpo));
  }

  @override
  Widget build(BuildContext context) {
    final pointer = switch (defaultTargetPlatform) {
      TargetPlatform.macOS || TargetPlatform.windows || TargetPlatform.linux => true,
      _ => false,
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      sectionHeading(
        context,
        'Continue listening',
        top: 20,
        action: pointer && (_before || _after)
          ? Row(mainAxisSize: MainAxisSize.min, children: [
              _PageArrow(glyph: Glyphs.chevronLeft, tooltip: 'Scroll left', onPressed: _before ? () => _page(-1) : null),
              _PageArrow(glyph: Glyphs.chevronRight, tooltip: 'Scroll right', onPressed: _after ? () => _page(1) : null),
            ])
          : null,
      ),
      LayoutBuilder(
        builder: (context, box) {
          // On a phone the next card shows its edge, so the row reads as one
          // that scrolls.
          final width = math.min(300.0, box.maxWidth * 0.84);
          _step = width + _gap;
          return NotificationListener<ScrollMetricsNotification>(
            onNotification: (_) {
              _measure();
              return false;
            },
            child: SingleChildScrollView(
              controller: _scroll,
              scrollDirection: Axis.horizontal,
              // Room for the cards' shadow, which falls below them.
              padding: const EdgeInsets.only(top: 2, bottom: 20),
              child: IntrinsicHeight(
                child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final (i, card) in widget.cards.indexed) ...[
                    if (i > 0) const SizedBox(width: _gap),
                    SizedBox(width: width, child: _Card(card: card, key: ValueKey(card.show.id))),
                  ],
                ]),
              ),
            ),
          );
        },
      ),
    ]);
  }
}

/// Between two cards.
const _gap = 12.0;

final class _PageArrow extends StatelessWidget {
  const _PageArrow({required this.glyph, required this.tooltip, required this.onPressed});
  final Glyph glyph;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      style: IconButton.styleFrom(hoverColor: p.held, fixedSize: const Size.square(44)),
      icon: GlyphIcon(glyph, size: 20, color: onPressed == null ? p.fgFaint : p.fg),
    );
  }
}

/// A show the listener is in the middle of: its artwork, its name, with
/// which part they're on if they go through it in order, the episode they'd
/// play next, and a play button that says how long it has left. Clicking it
/// opens the episode's notes.
final class _Card extends StatefulWidget {
  const _Card({super.key, required this.card});
  final ContinueCard card;

  @override
  State<_Card> createState() => _CardState();
}

final class _CardState extends State<_Card> {
  var _hovered = false;
  var _focused = false;

  @override
  Widget build(BuildContext context) {
    final card = widget.card;
    final s = Services.of(context);
    final e = card.episode;
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    // A series is its show; an episode on its own is its own picture.
    final (artwork, fallback) = card.part == null ? (e.artwork, card.show.artworkUrl) : (card.show.artworkUrl ?? e.artwork, e.artwork);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(brand.radiusTile),
        boxShadow: p.onInk ? null : const [brand.shadowSoft],
      ),
      child: Material(
        type: MaterialType.transparency,
        borderRadius: BorderRadius.circular(brand.radiusTile),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          borderRadius: BorderRadius.circular(brand.radiusTile),
          hoverColor: p.hover,
          focusColor: p.hover,
          onHover: (on) => setState(() => _hovered = on),
          onFocusChange: (on) => setState(() => _focused = on),
          onTap: () => unawaited(showEpisode(context, e)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 6, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Artwork(url: artwork, fallbackUrl: fallback, title: card.show.title, size: 56, radius: 12),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      _ShowLine(card: card, color: p.fgSoft),
                      const SizedBox(height: 2),
                      Text(
                        e.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: text.titleMedium!.copyWith(color: p.fg, fontSize: 15, height: 1.3),
                      ),
                    ]),
                  ),
                ]),
              ),
              const Spacer(),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: Align(alignment: AlignmentDirectional.centerStart, child: _Resume(card: card, lit: _hovered || _focused)),
                ),
                EpisodeMenu(
                  episode: e,
                  showLink: true,
                  // What only this menu has comes first.
                  playbackLeading: [
                    MenuEntry(
                      'Remove from Continue listening',
                      icon: Glyphs.minusCircle,
                      onPressed: () => s.library.removeFromContinue(card.show.id),
                    ),
                  ],
                ),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A card's show, and which part of it the card is in a series: a long name
/// is cut, the part never is.
final class _ShowLine extends StatelessWidget {
  const _ShowLine({required this.card, required this.color});
  final ContinueCard card;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(
      color: color,
      fontSize: 13,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // Past twice its size the part alone would outgrow the line.
    final scaler = MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 2);
    return Row(children: [
      Flexible(
        child: Text(
          card.show.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          // Cut, it ends at its ellipsis, with the part right after it.
          textWidthBasis: TextWidthBasis.longestLine,
          textScaler: scaler,
          style: style,
        ),
      ),
      if (card.part case (final n, final total)) Text(' · $n of $total', maxLines: 1, textScaler: scaler, style: style),
    ]);
  }
}

/// The part of a [_Resume] pill already played, over either of its grounds.
const _playedWash = Color(0x1F5165EE);

/// A card's play button: a mist pill in periwinkle that says how long the
/// episode has left, or how long it is, and nothing else; the part of it
/// already played is washed darker from the left, as on a sleeve's Play
/// pill. A pause while it plays, a spinner while it loads.
final class _Resume extends StatelessWidget {
  const _Resume({required this.card, required this.lit});
  final ContinueCard card;

  /// Its card is hovered or focused, and turned mist: the pill steps up to
  /// lavender to keep its edge.
  final bool lit;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final player = Services.of(context).player;
    final text = Theme.of(context).textTheme;
    final episode = card.episode;
    return PlaceBuilder(
      episode: episode,
      builder: (context, position) {
        final current = player.holds(episode);
        final playing = current && player.playing;
        final loading = current && player.loading;
        final duration = episode.duration;
        final fraction = switch (duration) {
          final d? when position > Duration.zero && d > Duration.zero => (position.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0),
          _ => 0.0,
        };
        final action = playing ? 'Pause' : (fraction > 0 ? 'Resume' : 'Play');
        final time = switch (duration) {
          null => null,
          final d when fraction > 0 => '${spokenDuration(d - position)} left',
          final d => spokenDuration(d),
        };
        return Tooltip(
          message: action,
          waitDuration: const Duration(milliseconds: 500),
          child: Semantics(
            button: true,
            label: playing || time == null ? action : '$action, $time',
            excludeSemantics: true,
            child: Material(
              color: lit ? p.tintHover : p.tint,
              shape: const StadiumBorder(),
              clipBehavior: Clip.antiAlias,
              child: Ink(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: const [_playedWash, _playedWash, Color(0x005165EE), Color(0x005165EE)],
                    stops: [0, fraction, fraction, 1],
                  ),
                ),
                child: InkWell(
                  // Lit already says it's hovered.
                  hoverColor: const Color(0x00000000),
                  onTap: () {
                    if (playing) return unawaited(player.pause());
                    doneTyping();
                    unawaited(startEpisode(context, episode));
                  },
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 16, 6),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        SizedBox.square(
                          dimension: 18,
                          child: loading
                            ? Padding(
                                padding: const EdgeInsets.all(2),
                                child: CircularProgressIndicator(strokeWidth: 2, color: p.onTint),
                              )
                            : GlyphIcon(playing ? Glyphs.pause : Glyphs.play, size: 18, color: p.onTint),
                        ),
                        const SizedBox(width: 8),
                        // At the largest text sizes it shrinks to fit: the
                        // time is never cut.
                        Flexible(
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              time ?? action,
                              maxLines: 1,
                              style: text.labelLarge!.copyWith(
                                color: p.onTint,
                                fontSize: 14,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

final class _RefreshButton extends StatelessWidget {
  const _RefreshButton({required this.refreshing, required this.onPressed});
  final bool refreshing;
  final Future<void> Function() onPressed;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Tooltip(
      message: refreshing ? 'Checking for new episodes…' : 'Check for new episodes',
      child: IconButton(
        onPressed: refreshing ? null : () => unawaited(onPressed()),
        style: IconButton.styleFrom(hoverColor: p.held),
        icon: refreshing
          ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.link))
          : GlyphIcon(Glyphs.sync, color: p.fgSoft),
      ),
    );
  }
}

/// Whether what plays goes on with the screen off for certain: the phone's and
/// the tablet's app. A computer that sleeps with its screen stops, and so may
/// a browser's page.
bool get _playsScreenOff => !kIsWeb && const {TargetPlatform.iOS, TargetPlatform.android}.contains(defaultTargetPlatform);

/// The first run: YouTube first, which most come for, and podcasts beside it.
final class _Welcome extends StatelessWidget {
  const _Welcome();

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final navigation = Navigation.of(context);
    final text = Theme.of(context).textTheme;
    return brand.panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          _playsScreenOff ? 'Play any YouTube video with your screen off' : 'Play YouTube like a podcast',
          style: text.titleLarge!.copyWith(fontSize: 24),
        ),
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Text(
            'Your podcasts play here too. It’s free, with no account.',
            style: text.bodyMedium!.copyWith(color: p.fgSoft),
          ),
        ),
        const SizedBox(height: 22),
        Wrap(spacing: 10, runSpacing: 10, children: [
          brand.accentShadow(
            enabled: true,
            child: TextButton.icon(
              style: p.button(brand.Tone.accent),
              onPressed: () => navigation.openSearch(youtube: true),
              icon: const YouTubeMark(size: 20),
              label: const Text('Search YouTube'),
            ),
          ),
          TextButton.icon(
            style: p.button(brand.Tone.quiet),
            onPressed: () => navigation.openSearch(youtube: false),
            icon: const GlyphIcon(Glyphs.search, size: 20),
            label: const Text('Find a podcast'),
          ),
        ]),
      ]),
    );
  }
}

/// An unplayed count, for show tiles.
String unplayedLabel(Podcast p) => p.unplayed == 0 ? '' : (p.unplayed > 99 ? '99+' : '${p.unplayed}');
