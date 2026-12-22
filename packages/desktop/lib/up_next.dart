// Up Next: what plays after the episode playing, in order. It's the last tab
// in Now Playing (now_playing.dart) and, while nothing is loaded, a sheet the
// mini player opens. Drag to reorder; swipe or ✕ to take one off; a tap plays.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'free_plan.dart' show startEpisode;
import 'library.dart' show PodcastEpisode;
import 'marks.dart';
import 'theme.dart' as brand;
import 'ui.dart';

/// Up Next in a sheet of paper over the window, for when nothing is loaded
/// and there's no Now Playing to hold it. Playing one closes it. One at a time.
Future<void> showUpNextSheet(BuildContext context) async {
  if (_sheet) return;
  _sheet = true;
  try {
    await _showSheet(context);
  } finally {
    _sheet = false;
  }
}

var _sheet = false;

Future<void> _showSheet(BuildContext context) => showSheet(
  context,
  maxWidth: 720,
  (context) {
    final library = Services.of(context).library;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) {
        final end = MediaQuery.paddingOf(context).bottom;
        final empty = library.queue.isEmpty;
        final list = CustomScrollView(shrinkWrap: empty, slivers: [
          UpNextSliver(
            title: true,
            edge: 24,
            padding: EdgeInsets.only(bottom: end + 28),
            onPlay: (episode) {
              final root = Navigator.of(context, rootNavigator: true)..pop();
              unawaited(startEpisode(root.context, episode));
            },
          ),
        ]);
        // Empty, the sheet is only as tall as what it says.
        return empty ? list : FractionallySizedBox(heightFactor: 0.75, child: list);
      },
    );
  },
);

/// The queue, then what plays after it from the show playing. Its text starts
/// and ends [edge] in from the sides of [padding]. A sliver, so dragging an
/// episode past the end of the screen scrolls the page it's on.
final class UpNextSliver extends StatelessWidget {
  const UpNextSliver({super.key, required this.edge, this.padding = EdgeInsets.zero, this.title = false, this.onPlay});
  final double edge;
  final EdgeInsets padding;

  /// Headed Up Next, where no tab says so, in place of how much there is.
  final bool title;

  /// Plays one that was tapped, if not where it is.
  final void Function(PodcastEpisode episode)? onPlay;

  /// The drag handle's width and ✕'s: a finger's.
  static const _grip = 44.0;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final library = s.library;
    return ListenableBuilder(
      listenable: Listenable.merge([library, s.player]),
      builder: (context, _) {
        final p = brand.Surface.of(context);
        final text = Theme.of(context).textTheme;
        final queue = library.queue;
        // A part of a show gone through in order plays on into the next, which
        // may be waiting here already.
        final following = switch (s.player.following) {
          final e? when !library.queued(e.id) => e,
          _ => null,
        };
        // The handle's dots and ✕ are drawn at the edges, their targets around them.
        final lead = edge - 16;
        final play = onPlay ?? (e) => unawaited(startEpisode(context, e));
        Widget line(String words) => Padding(
          padding: EdgeInsets.fromLTRB(edge, queue.isEmpty ? 10 : 20, edge, 4),
          child: Text(words, style: text.bodyMedium!.copyWith(color: p.fgSoft)),
        );
        return SliverPadding(
          padding: padding,
          sliver: SliverMainAxisGroup(slivers: [
            if (title || queue.isNotEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(edge, 0, edge - 14, 0),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 44),
                    child: Row(children: [
                      Expanded(
                        child: title
                          ? Text('Up Next', style: text.titleLarge)
                          : Text(_howMuch(queue), style: text.bodyMedium!.copyWith(color: p.fgSoft, fontFeatures: const [FontFeature.tabularFigures()])),
                      ),
                      if (queue.isNotEmpty)
                        TextButton(
                          style: _clear(p),
                          onPressed: library.clearQueue,
                          child: const Text('Clear'),
                        ),
                    ]),
                  ),
                ),
              ),
            SliverReorderableList(
              itemCount: queue.length,
              onReorderItem: library.reorder,
              // Lifted into the window's overlay, out from under the surface.
              proxyDecorator: (child, _, _) => brand.Surface(
                palette: p,
                child: Material(
                  color: p.onInk ? brand.inkFloat : brand.white,
                  borderRadius: BorderRadius.circular(14),
                  shadowColor: const Color(0x00000000),
                  child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(14), boxShadow: p.onInk ? const [brand.shadowFloat] : const [brand.shadowSoft]),
                    child: child,
                  ),
                ),
              ),
              itemBuilder: (context, i) {
                final e = queue[i];
                return Dismissible(
                  key: ValueKey(e.id),
                  direction: DismissDirection.endToStart,
                  onDismissed: (_) => library.dequeue(e.id),
                  background: Container(
                    alignment: Alignment.centerRight,
                    padding: EdgeInsets.only(right: edge),
                    color: p.danger.withValues(alpha: 0.08),
                    child: GlyphIcon(Glyphs.queueRemove, color: p.danger),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(left: lead, right: edge - 16),
                    child: Row(children: [
                      ReorderableDragStartListener(
                        index: i,
                        child: MouseRegion(
                          cursor: SystemMouseCursors.grab,
                          child: Semantics(
                            label: 'Move ${e.title}',
                            child: SizedBox(
                              width: _grip,
                              height: 56,
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Padding(padding: const EdgeInsets.only(left: 8), child: GlyphIcon(Glyphs.drag, color: p.fgFaint)),
                              ),
                            ),
                          ),
                        ),
                      ),
                      Expanded(child: _UpNextRow(episode: e, onPlay: () => play(e))),
                      SizedBox(
                        width: _grip,
                        height: _grip,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          tooltip: 'Remove from Up Next',
                          style: IconButton.styleFrom(hoverColor: p.hover, tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                          onPressed: () => library.dequeue(e.id),
                          icon: GlyphIcon(Glyphs.close, size: 20, color: p.fgSoft),
                        ),
                      ),
                    ]),
                  ),
                );
              },
            ),
            if (following != null) ...[
              SliverToBoxAdapter(child: line('${queue.isEmpty ? 'Then' : 'After those'}, from ${following.podcastTitle}')),
              SliverToBoxAdapter(
                child: Padding(
                  // Its cover under the queue's, or at the edge on its own.
                  padding: EdgeInsets.only(left: queue.isEmpty ? edge - _UpNextRow.inset : lead + _grip, right: edge - _UpNextRow.inset),
                  child: _UpNextRow(
                    episode: following,
                    withShow: false,
                    // As when the episode ends, so its show plays on after it.
                    onPlay: () => queue.isEmpty && onPlay == null ? unawaited(s.player.playNext()) : play(following),
                  ),
                ),
              ),
            ] else if (queue.isEmpty)
              SliverToBoxAdapter(
                child: line('Nothing up next. Choose “Play next” or “Play last” on any episode, and it waits here, in order.'),
              ),
          ]),
        );
      },
    );
  }

  static ButtonStyle _clear(brand.Palette p) =>
    brand.button(p.onInk ? brand.Tone.quietOnInk : brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
      padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
      backgroundColor: WidgetStateProperty.fromMap({
        WidgetState.hovered | WidgetState.pressed: p.hover,
        WidgetState.any: p.hover.withValues(alpha: 0),
      }),
    );

  /// `5 episodes · 3 h 8 min`: what's left of each, when every length is known.
  static String _howMuch(List<PodcastEpisode> queue) {
    final count = '${queue.length} ${queue.length == 1 ? 'episode' : 'episodes'}';
    var left = Duration.zero;
    for (final e in queue) {
      final remaining = e.remaining;
      if (remaining == null) return count;
      left += remaining;
    }
    return '$count · ${spokenDuration(left)}';
  }
}

/// An episode waiting: its cover, its show and length, its title. The row has
/// no room for a play button, so a tap plays it; a right-click or a long press
/// opens its notes, with everything else that can be done with it.
final class _UpNextRow extends StatelessWidget {
  const _UpNextRow({required this.episode, this.withShow = true, required this.onPlay});
  final PodcastEpisode episode;
  final bool withShow;
  final VoidCallback onPlay;

  /// How far its cover sits in from its hover's edge.
  static const inset = 8.0;

  @override
  Widget build(BuildContext context) {
    final e = episode;
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final meta = text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]);
    // How long it takes counts here, more than when it came out: a long show's
    // name gives way to it.
    final length = switch (e.remaining) {
      final left? when e.live == null => e.started ? '${spokenDuration(left)} left' : spokenDuration(left),
      _ => null,
    };
    void open() => unawaited(showEpisode(context, e));
    return Semantics(
      button: true,
      onTapHint: 'Play',
      onLongPressHint: 'Open',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          hoverColor: p.hover,
          onTap: onPlay,
          onSecondaryTap: open,
          onLongPress: open,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(inset, 10, inset, 10),
            child: Row(children: [
              Artwork(url: e.artwork, title: e.podcastTitle, size: 52),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    Flexible(child: Text(length == null || !withShow ? episodeMeta(e, withShow: withShow) : e.from, maxLines: 1, overflow: TextOverflow.ellipsis, style: meta)),
                    if (length != null && withShow) Text(' · $length', maxLines: 1, style: meta),
                  ]),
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
        ),
      ),
    );
  }
}
