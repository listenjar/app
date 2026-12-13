// What YouTube found, as rows: Search's (search_page.dart) and those of a
// podcast of the listener's own (own_search.dart), in the colours of the
// page they're on. [YouTubeSearch] asks it, for a query or a pasted link.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show SourceKind;
import 'library.dart' show PodcastEpisode;
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'net_image.dart';
import 'podcasts.dart' show sourceOf;
import 'shared_links.dart' show OwnPodcast, ownPodcasts;
import 'theme.dart' as brand;
import 'ui.dart';
import 'youtube.dart';

final _log = Logger('youtube.search');

/// How long typing rests before it's searched.
const searchDelay = Duration(milliseconds: 350);

/// What YouTube says to what's being typed: results for a query, the one
/// thing a pasted link is. Answers are kept, so typing back to one doesn't
/// ask again.
final class YouTubeSearch extends ChangeNotifier {
  YouTubeSearch(this._youtube);
  final YouTubeService _youtube;
  final _life = CancellationToken();

  String _query = '';
  SourceRefKind? _kind;
  CancellationToken? _asking;
  final _found = <(String, SourceRefKind?), List<SearchResult>>{};
  final _failed = <(String, SourceRefKind?), Object>{};

  /// What's asked, trimmed.
  String get query => _query;

  /// The pasted link [query] is.
  YouTubeLink? get link => parseYouTubeLink(_query);

  /// A pasted link by its canonical URL, so each way to write it is one; a
  /// query with the kind it's asked for.
  (String, SourceRefKind?) get _key => switch (link) {
    final link? => (link.url, null),
    null => (_query, _kind),
  };

  bool get busy => _asking != null;

  /// What YouTube found, once it answered.
  List<SearchResult>? get results => _found[_key];

  /// Why it didn't.
  Object? get error => _failed[_key];

  /// Asks for [text], of everything or of one [kind]: typing, once it rests;
  /// a link, or [now], at once. A query that failed is asked again.
  Future<void> ask(String text, {SourceRefKind? kind, bool now = false}) async {
    final query = text.trim();
    if (query == _query && kind == _kind && !now) return;
    _asking?.cancel();
    _asking = null;
    _query = query;
    _kind = kind;
    final key = _key;
    final link = this.link;
    _failed.remove(key);
    if (query.isEmpty || _found.containsKey(key)) return notifyListeners();
    final asking = _asking = CancellationToken();
    notifyListeners();
    try {
      if (!now && link == null) await Future<void>.delayed(searchDelay).asCancellable(asking);
      final token = _life.merge(asking).merge(TimeoutCancellationToken(const Duration(seconds: 30)));
      final session = await _youtube.session(token);
      _found[key] = link == null ? await session.search(query, token, kind: kind) : [await session.lookup(sourceOf(link), token)];
    } on CancelledException {
      if (asking.isCancelled || _life.isCancelled) return;
      _failed[key] = 'YouTube took too long to answer';
    } catch (e, stack) {
      if (asking.isCancelled || _life.isCancelled) return;
      _log.warning('Search failed', e, stack);
      _failed[key] = e;
    }
    if (_asking != asking) return;
    _asking = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _life.cancel();
    _asking?.cancel();
    super.dispose();
  }
}

/// The video at [link] as the episode it became when it was played or kept,
/// if it was: the player knows it by that, as it knows any other episode.
PodcastEpisode? videoEpisode(BuildContext context, YouTubeLink? link) =>
  link == null || link.kind != SourceKind.video ? null : Services.of(context).library.youtubeVideo(link.id);

/// Where a video can be kept: the Library, or a podcast of the listener's
/// own ([add], null for a new one).
List<Widget> addVideoMenu(
  BuildContext context, {
  required bool kept,
  required VoidCallback keep,
  VoidCallback? remove,
  required void Function(OwnPodcast? own) add,
}) => [
  if (kept && remove != null)
    MenuEntry('Remove from Library', icon: Glyphs.minusCircle, danger: true, onPressed: remove)
  else
    MenuEntry(kept ? 'In your Library' : 'Add to Library', icon: kept ? Glyphs.saved : Glyphs.save, onPressed: kept ? null : keep),
  const MenuDivider(),
  const MenuHeader('Add to a podcast of yours'),
  for (final own in ownPodcasts(context)) MenuEntry(own.title, icon: Glyphs.podcast, onPressed: () => add(own)),
  MenuEntry('New podcast…', icon: Glyphs.plus, onPressed: () => add(null)),
];

/// How far the listener got in [e], once they started it.
double? progressOf(PodcastEpisode e) => switch (e.duration) {
  final d? when e.started && d > Duration.zero => (e.position.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0),
  _ => null,
};

/// Below this width a row is compact: what's beside its title is icons.
const compactRow = 480.0;

final class ResultRow extends StatefulWidget {
  const ResultRow({super.key, required this.leading, required this.title, required this.subtitle, this.details = '', required this.trailing, required this.onTap, this.menu});
  final Widget leading;
  final String title;
  final String subtitle;

  /// A line of its own under [subtitle].
  final String details;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// What else it does, beside [trailing]: a long press, or a secondary
  /// click, opens it where it was pressed.
  final List<Widget>? menu;

  @override
  State<ResultRow> createState() => _ResultRowState();
}

final class _ResultRowState extends State<ResultRow> {
  bool _hover = false;

  /// Where the last press came down, for a long press's menu to open at.
  Offset _down = Offset.zero;

  @override
  Widget build(BuildContext context) => switch (widget.menu) {
    final items? when items.isNotEmpty => Dropdown(
      items: items,
      builder: (context, menu) => Listener(
        onPointerDown: (e) => _down = e.localPosition,
        child: _row(context, held: () => menu.open(position: _down), secondary: (at) => menu.open(position: at)),
      ),
    ),
    _ => _row(context),
  };

  Widget _row(BuildContext context, {VoidCallback? held, ValueChanged<Offset>? secondary}) {
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: brand.quick,
        decoration: BoxDecoration(color: _hover ? p.hover : p.hover.withValues(alpha: 0), borderRadius: BorderRadius.circular(14)),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: widget.onTap,
          onLongPress: held,
          onSecondaryTapUp: secondary == null ? null : (d) => secondary(d.localPosition),
          child: Padding(
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              widget.leading,
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(color: p.fg, fontSize: 15, height: 1.3)),
                  for (final (i, line) in [widget.subtitle, widget.details].where((l) => l.isNotEmpty).indexed) ...[
                    SizedBox(height: i == 0 ? 4 : 0),
                    Text(
                      line,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13, fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                ]),
              ),
              if (widget.trailing case final trailing?) ...[const SizedBox(width: 8), trailing],
            ]),
          ),
        ),
      ),
    );
  }
}

/// A result's picture: a video's frame with its length on it and, once
/// started, how far the listener got along its foot; a playlist's with its
/// size; a channel's round avatar. [square], it's a show's square cover
/// [width] wide, the middle of a frame or the whole of an avatar, as
/// Library and Up Next show them, with nothing on it.
final class ResultThumbnail extends StatelessWidget {
  const ResultThumbnail({super.key, required this.result, required this.width, this.episode, this.snug = false, this.square = false});
  final SearchResult result;
  final double width;
  final bool square;

  /// A channel's avatar takes its own width alone, with no frames above or
  /// below it to line up with.
  final bool snug;

  /// The video as an episode, once it was played or kept.
  final PodcastEpisode? episode;

  @override
  Widget build(BuildContext context) {
    final height = width * 9 / 16;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final placeholder = ColoredBox(color: brand.Surface.of(context).track);
    Widget image(double w) => switch (result.thumbnailUrl) {
      null => placeholder,
      final url => Image(
        image: netImage(url, cacheWidth: (w * dpr).round()),
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => placeholder,
        frameBuilder: (_, child, frame, sync) => sync || frame != null ? child : placeholder,
      ),
    };
    if (square) {
      return Semantics(
        excludeSemantics: true,
        child: ClipRRect(
          // As [Artwork] rounds a cover this size.
          borderRadius: BorderRadius.circular((width * 0.16).clamp(8.0, 24.0)),
          // A frame is decoded as wide as it is, for its middle to fill the
          // square sharp.
          child: SizedBox.square(dimension: width, child: image(result.kind == SourceRefKind.channel ? width : width * 16 / 9)),
        ),
      );
    }
    if (result.kind == SourceRefKind.channel) {
      return SizedBox(
        width: snug ? height : width,
        height: height,
        child: Center(child: ClipOval(child: SizedBox.square(dimension: height, child: image(height)))),
      );
    }
    final player = Services.of(context).player;
    return Semantics(
      excludeSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: SizedBox(
          width: width,
          height: height,
          child: ListenableBuilder(
            listenable: player,
            builder: (context, _) {
              final e = episode;
              final playing = e != null && player.holds(e) && player.playing;
              final progress = e == null ? null : progressOf(e);
              return Stack(fit: StackFit.expand, children: [
                image(width),
                if (playing)
                  const Positioned(right: 6, bottom: 9, child: _Badge(icon: Glyphs.playing, label: 'Playing', accent: true))
                else if (result.live case final live?)
                  Positioned(right: 6, bottom: 6, child: _Badge(label: live == LiveState.live ? 'LIVE' : 'UPCOMING', live: live == LiveState.live))
                else if (result.badge case final badge?)
                  Positioned(
                    right: 6,
                    bottom: progress == null ? 6 : 9,
                    child: _Badge(
                      icon: result.kind != SourceRefKind.playlist ? null : result.podcast ? Glyphs.podcast : Glyphs.queue,
                      label: badge,
                    ),
                  ),
                if (progress != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: 3,
                    child: ColoredBox(
                      color: const Color(0x66FFFFFF),
                      child: FractionallySizedBox(alignment: Alignment.centerLeft, widthFactor: progress, child: const ColoredBox(color: brand.accent)),
                    ),
                  ),
              ]);
            },
          ),
        ),
      ),
    );
  }
}

/// A small ink tag over a thumbnail: a length, a playlist's size, that it's
/// live, or that it's playing.
final class _Badge extends StatelessWidget {
  const _Badge({required this.label, this.icon, this.accent = false, this.live = false});
  final String label;
  final Glyph? icon;
  final bool accent;
  final bool live;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: accent ? brand.accent : const Color(0xD90A0B0F), borderRadius: BorderRadius.circular(6)),
    child: Padding(
      padding: EdgeInsets.fromLTRB(icon == null ? 6 : 4, 3, 6, 3),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon case final icon?) ...[GlyphIcon(icon, size: 13, color: brand.white), const SizedBox(width: 3)],
        if (live) ...[const LiveDot(color: brand.dangerOnInk), const SizedBox(width: 5)],
        Text(
          label,
          style: const TextStyle(color: brand.white, fontSize: 12, fontWeight: FontWeight.w600, height: 1.15, fontFeatures: [FontFeature.tabularFigures()]),
        ),
      ]),
    ),
  );
}

final class ResultSpinner extends StatelessWidget {
  const ResultSpinner({super.key});
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 40,
    child: Center(child: SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: brand.Surface.of(context).link))),
  );
}

/// What leads a result: square artwork for shows and episodes, wide frames
/// for videos and playlists, round avatars for channels.
enum ResultShape { square, frame, round }

/// The width [ResultThumbnail] takes in a list of channels alone.
const avatarWidth = 112.0;

/// Rows of grey while results come, the shape of what's coming.
final class ResultsSkeleton extends StatelessWidget {
  const ResultsSkeleton({super.key, this.rows = 5, this.shape = ResultShape.square});
  final int rows;
  final ResultShape shape;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    final track = brand.Surface.of(context).track;
    final (width, height, radius) = switch (shape) {
      ResultShape.square => (60.0, 60.0, 10.0),
      ResultShape.frame when box.maxWidth - 32 < compactRow => (120.0, 67.5, 12.0),
      ResultShape.frame => (160.0, 90.0, 12.0),
      ResultShape.round => (avatarWidth * 9 / 16, avatarWidth * 9 / 16, 999.0),
    };
    return rowsPanel([
      for (var i = 0; i < rows; i++)
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(children: [
            Container(
              width: width,
              height: height,
              decoration: BoxDecoration(color: track, borderRadius: BorderRadius.circular(radius)),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                FractionallySizedBox(widthFactor: 0.6 - i * 0.05, child: Container(height: 14, decoration: BoxDecoration(color: track, borderRadius: BorderRadius.circular(4)))),
                const SizedBox(height: 8),
                FractionallySizedBox(widthFactor: 0.35, child: Container(height: 11, decoration: BoxDecoration(color: track, borderRadius: BorderRadius.circular(4)))),
              ]),
            ),
          ]),
        ),
    ]);
  });
}
