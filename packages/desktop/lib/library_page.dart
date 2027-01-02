// Library: every show the listener follows, as a wall of covers or a list
// of rows, in the order they picked, each saying who makes it, when it last
// had an episode and how many they haven't heard. The listener's Listenjar RSS feeds are shows here like any other,
// each saying what its sync is doing, and one with nothing uploaded yet
// waits here too. Podcasts of the listener's own start here, and on phones
// the way to Downloads.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show Feed, SourceKind;
import 'cloud.dart';
import 'downloads_page.dart';
import 'home_page.dart' show unplayedLabel;
import 'cloud_shows.dart' show feedOf, pendingFeeds;
import 'library.dart';
import 'marks.dart';
import 'menu.dart';
import 'patch_notice.dart';
import 'settings_page.dart' show importOpml;
import 'shell.dart';
import 'show_page.dart';
import 'sync.dart' show FeedPhase;
import 'theme.dart' as brand;
import 'ui.dart';
import 'zoom.dart';

final class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final s = Services.of(context);
    final wide = MediaQuery.sizeOf(context).width >= wideWidth;
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.podcasts, s.feeds, s.account]),
      builder: (context, _) {
        final shows = s.library.podcasts;
        // A feed made on another device is a show here a moment later
        // (cloud_shows.dart); till then, its feed.
        final pending = pendingFeeds(s.library, s.feeds.feeds);
        final count = shows.length + pending.length;
        final entries = [
          for (final feed in pending) _feedEntry(context, feed),
          for (final show in shows) _showEntry(context, show, feedOf(s.feeds, show)),
        ];
        return PageBody(
          title: 'Library',
          maxWidth: 1100,
          actions: [
            // Where the sidebar doesn't have Downloads, More here does.
            if (sidebarHasSections(context)) ...[
              TextButton.icon(
                style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
                onPressed: () => unawaited(createPodcast(context)),
                icon: const GlyphIcon(Glyphs.plus, size: 18),
                label: const Text('New podcast'),
              ),
              if (count > 0) ...[
                const SizedBox(width: 4),
                Dropdown(
                  align: MenuAlign.end,
                  items: _viewAndOrder(s.library),
                  builder: (context, menu) => MoreButton(menu: menu, tooltip: 'View and sort'),
                ),
              ],
            ] else
              _PhoneActions(shows: count > 0),
          ],
          children: [
            const UpdateNotice(padding: EdgeInsets.only(top: 8, bottom: 16)),
            if (s.account.user != null && s.feeds.storageFull) ...[const SizedBox(height: 8), const StorageFullNotice(), const SizedBox(height: 16)],
            if (s.feeds.feedsError case final error? when s.account.user != null) ...[
              const SizedBox(height: 8),
              problem(context, failure('Couldn’t load your Listenjar podcasts', error, other: 'Sync again in Settings.'), error: error),
              const SizedBox(height: 16),
            ],
            if (count == 0) ...[
              const SizedBox(height: 16),
              EmptyState(
                title: 'Nothing here yet',
                body: 'Shows you follow collect here, with their new episodes counted, and so do podcasts you make from YouTube videos. '
                  'Search for a show, or paste its RSS link into search.',
                actions: [
                  brand.accentShadow(
                    enabled: true,
                    child: TextButton(
                      style: p.button(brand.Tone.accent),
                      onPressed: () => Navigation.of(context).openSearch(youtube: false),
                      child: const Text('Find a podcast'),
                    ),
                  ),
                  TextButton(
                    style: p.button(brand.Tone.quiet),
                    onPressed: () => importOpml(context),
                    child: const Text('Import from another app'),
                  ),
                ],
              ),
            ] else ...[
              Text(
                '$count ${count == 1 ? 'show' : 'shows'}',
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft),
              ),
              SizedBox(height: wide ? 20 : 14),
              switch (s.library.showsView) {
                ShowsView.covers => _CoverWall(entries: entries, compact: !wide),
                ShowsView.list => rowsPanel([for (final e in entries) _ShowRow(key: e.key, entry: e, narrow: !wide)]),
              },
            ],
          ],
        );
      },
    );
  }

  /// A show, saying what its sync is doing while it's in the listener's
  /// Cloud.
  _Entry _showEntry(BuildContext context, Podcast show, Feed? cloudFeed) {
    final s = Services.of(context);
    final feed = cloudFeed != null && cloudFeed.inCloud ? cloudFeed : null;
    final sync = feed == null ? null : s.feeds.statusOf(feed);
    return _Entry(
      key: ValueKey('show ${show.id}'),
      title: show.title,
      artworkUrl: show.artworkUrl,
      kind: switch (show) {
        _ when show.isOwn => (false, 'Your podcast'),
        _ when show.isYouTube => (true, 'Video'),
        _ when show.isChannel => (true, 'Channel'),
        _ when show.kind == PodcastKind.youtubeFeed => (true, 'Playlist'),
        _ => (false, ''),
      },
      // A channel and a podcast of the listener's own are their own makers.
      maker: show.isChannel || show.isOwn ? '' : show.author,
      updated: show.latestAt,
      count: unplayedLabel(show),
      status: switch (feed == null ? null : feedTileStatus(feed, sync, playable: true)) {
        final st? => st,
        _ when s.podcasts.refreshing.contains(show.id) => ('Checking…', false),
        _ when s.podcasts.paused(show) => ('New videos paused', false),
        _ when show.refreshError != null && !s.podcasts.offline => ('Couldn’t refresh', true),
        _ => null,
      },
      fraction: sync?.phase == FeedPhase.syncing ? sync?.fraction : null,
      open: (from) => _open(
        context,
        from,
        artwork: show.artworkUrl,
        title: show.title,
        page: ShowPage(podcastId: show.id),
      ),
    );
  }

  /// A Listenjar feed with no episode published yet.
  _Entry _feedEntry(BuildContext context, Feed feed) {
    final sync = Services.of(context).feeds.statusOf(feed);
    return _Entry(
      key: ValueKey('feed ${feed.id}'),
      title: feed.title,
      artworkUrl: feed.imageUrl,
      kind: switch (feed.source?.kind) {
        null => (false, 'Your podcast'),
        SourceKind.video => (true, 'Video'),
        SourceKind.playlist => (true, 'Playlist'),
        SourceKind.channel => (true, 'Channel'),
      },
      maker: '',
      updated: null,
      count: '',
      status: feedTileStatus(feed, sync, playable: false),
      fraction: sync?.phase == FeedPhase.syncing ? sync?.fraction : null,
      open: (from) => _open(
        context,
        from,
        artwork: feed.imageUrl,
        title: feed.title,
        page: ShowPage.feed(feedId: feed.id),
      ),
    );
  }

  /// The show's page grows out of its cover (zoom.dart), onto Library's
  /// stack.
  void _open(BuildContext context, GlobalKey<ZoomSourceState> from, {required String? artwork, required String title, required Widget page}) =>
    unawaited(zoomOpen(context, from: from, artwork: artwork, title: title, page: page));
}

/// How Library draws the shows and in what order: More's choices on a
/// phone, and a menu of their own beside New podcast on a wide window.
List<Widget> _viewAndOrder(Library library) => [
  const MenuHeader('View'),
  for (final (view, label) in const [(ShowsView.covers, 'Covers'), (ShowsView.list, 'List')])
    MenuEntry(label, checked: library.showsView == view, onPressed: () => library.showsView = view),
  const MenuDivider(),
  const MenuHeader('Sort by'),
  for (final (order, label) in const [
    (LibraryOrder.latest, 'Newest episode'),
    (LibraryOrder.name, 'Name'),
    (LibraryOrder.followed, 'Recently followed'),
  ])
    MenuEntry(label, checked: library.showOrder == order, onPressed: () => library.showOrder = order),
];

/// A show or a feed, as a tile or a row draws it: its cover, name and
/// maker, what's wrong or under way, then when its newest episode came out
/// and how many the listener hasn't heard, as Apple's Podcasts
/// says it under a cover ("Yesterday · 3 new", "Updated Nov 30").
final class _Entry {
  const _Entry({
    required this.key,
    required this.title,
    required this.artworkUrl,
    required this.kind,
    required this.maker,
    required this.updated,
    required this.count,
    required this.status,
    required this.fraction,
    required this.open,
  });
  final Key key;
  final String title;
  final String? artworkUrl;

  /// Whether it's YouTube's, and what it is in a word: Video, Playlist,
  /// Channel or Your podcast; empty for a podcast's feed, which is what a
  /// show is unless it says.
  final (bool, String) kind;

  /// Who makes it, where that isn't the show itself.
  final String maker;

  /// What it is and who makes it: "Playlist · Tim Pool Show", "Channel",
  /// "Scicomm Media", and a podcast with no maker named just "Podcast".
  String get byline => switch ([if (kind.$2.isNotEmpty) kind.$2, if (maker.isNotEmpty) maker]) {
    [] => 'Podcast',
    final parts => parts.join(' · '),
  };

  /// What it is, for a screen reader.
  String get spokenKind => switch (kind) {
    (true, final word) => 'YouTube ${word.toLowerCase()}',
    (false, '') => 'Podcast',
    (false, final word) => word,
  };

  /// When its newest episode came out.
  final DateTime? updated;

  /// Unplayed episodes, or empty.
  final String count;

  /// What's wrong or under way, and whether it's wrong.
  final (String, bool)? status;

  /// How far the episode syncing now has got.
  final double? fraction;

  /// Opens the show, out of its cover.
  final void Function(GlobalKey<ZoomSourceState> from) open;

  /// When its newest episode came out, in words short enough for a
  /// phone's cover: a day of an earlier year says only its month and year.
  String? get when => switch (updated) {
    final at? when at.toLocal().year != DateTime.now().year && DateTime.now().difference(at).inDays >= 7 =>
      '${spokenDate(at).split(' ').first} ${at.toLocal().year}',
    final at? => spokenDate(at),
    null => null,
  };

  /// When, and how many new: "Yesterday · 3 new", "Updated today".
  String? get facts => switch ((when, count)) {
    (final day, final count) when count.isNotEmpty => [?day, '$count new'].join(' · '),
    (final day?, _) => 'Updated ${day == 'Today' || day == 'Yesterday' ? day.toLowerCase() : day}',
    _ => null,
  };

  String get semantics => [title, spokenKind, if (maker.isNotEmpty) maker, ?status?.$1, ?facts].join(', ');
}

/// The lines under a cover or beside it: what it is and who makes it, led
/// by YouTube's mark or a podcast's; what's wrong or under way, if
/// anything; then when, and how many new in periwinkle.
final class _Lines extends StatelessWidget {
  const _Lines({required this.entry, required this.size, required this.soft, required this.gap});
  final _Entry entry;
  final double size;
  final Color soft;
  final double gap;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final style = Theme.of(context).textTheme.bodySmall!.copyWith(fontSize: size, color: soft, height: 1.3);
    final e = entry;
    Widget line(InlineSpan span) => Text.rich(span, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
    final facts = e.facts;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(height: gap),
      line(TextSpan(children: [
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: EdgeInsetsDirectional.only(end: size * 0.35),
            child: e.kind.$1 ? YouTubeMark(size: size + 2, color: soft) : GlyphIcon(Glyphs.podcast, size: size + 1, color: soft),
          ),
        ),
        TextSpan(text: e.byline),
      ])),
      // What's wrong or under way gets a line of its own while it lasts,
      // since a phone's cover has no room for it beside how many are new.
      if (e.status case (final said, final failed)) ...[
        SizedBox(height: gap),
        line(TextSpan(text: said, style: failed ? TextStyle(color: p.danger) : null)),
      ],
      if (facts != null) ...[
        SizedBox(height: gap),
        line(TextSpan(children: [
          if (e.count.isEmpty)
            TextSpan(text: facts)
          else ...[
            if (e.when case final day?) TextSpan(text: '$day · '),
            TextSpan(
              text: '${e.count} new',
              style: TextStyle(color: p.link, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()]),
            ),
          ],
        ])),
      ],
    ]);
  }
}

/// The shows as a wall of covers. On a phone, three across at least, so a
/// screen holds about a dozen; on a wide window, covers about the size of a
/// shelf's 160px, three across at least.
final class _CoverWall extends StatelessWidget {
  const _CoverWall({required this.entries, required this.compact});
  final List<_Entry> entries;
  final bool compact;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final gap = compact ? 12.0 : 20.0;
      final columns = compact
        ? ((box.maxWidth + gap) / (100 + gap)).floor().clamp(3, 6)
        : ((box.maxWidth + gap) / (160 + gap)).floor().clamp(3, 8);
      final tile = (box.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(spacing: gap, runSpacing: compact ? 20 : 26, children: [
        for (final e in entries) _ShowTile(key: e.key, entry: e, size: tile, compact: compact),
      ]);
    },
  );
}

final class _ShowTile extends StatefulWidget {
  const _ShowTile({super.key, required this.entry, required this.size, required this.compact});
  final _Entry entry;
  final double size;

  /// A phone's wall: smaller corners, marks and type for a smaller cover,
  /// in the same proportions as a shelf's.
  final bool compact;

  @override
  State<_ShowTile> createState() => _ShowTileState();
}

final class _ShowTileState extends State<_ShowTile> {
  bool _hover = false;
  final _cover = GlobalKey<ZoomSourceState>();

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final e = widget.entry;
    final compact = widget.compact;
    final radius = compact ? 12.0 : 18.0;
    return SizedBox(
      width: widget.size,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () => e.open(_cover),
          child: Semantics(
            button: true,
            label: e.semantics,
            excludeSemantics: true,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ZoomSource(
                key: _cover,
                radius: radius,
                child: AnimatedContainer(
                duration: brand.quick,
                curve: brand.easeOutExpo,
                transform: Matrix4.translationValues(0, _hover ? -3 : 0, 0),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  boxShadow: [_hover ? brand.shadowFloat : brand.shadowSoft],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: Stack(children: [
                    Artwork(url: e.artworkUrl, title: e.title, size: widget.size, radius: radius),
                    if (e.fraction case final fraction?)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: LinearProgressIndicator(value: fraction, minHeight: 3, color: brand.accent, backgroundColor: const Color(0x66FFFFFF)),
                      ),
                  ]),
                ),
                ),
              ),
              SizedBox(height: compact ? 8 : 10),
              Text(
                e.title,
                maxLines: _titleLines(e.title),
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium!.copyWith(fontSize: compact ? 13.5 : 14.5, height: 1.25),
              ),
              _Lines(entry: e, size: compact ? 12 : 12.5, soft: p.fgSoft, gap: 1),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A show as a row: its cover beside its name and the lines under it. A
/// phone's screen holds about seven.
final class _ShowRow extends StatefulWidget {
  const _ShowRow({super.key, required this.entry, required this.narrow});
  final _Entry entry;
  final bool narrow;

  @override
  State<_ShowRow> createState() => _ShowRowState();
}

final class _ShowRowState extends State<_ShowRow> {
  bool _hover = false;
  final _cover = GlobalKey<ZoomSourceState>();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    final e = widget.entry;
    final art = widget.narrow ? 56.0 : 64.0;
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: brand.quick,
        curve: brand.easeOutExpo,
        decoration: BoxDecoration(
          color: _hover ? p.hover : p.hover.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(14),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => e.open(_cover),
          child: Semantics(
            button: true,
            label: e.semantics,
            excludeSemantics: true,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(children: [
                ZoomSource(
                  key: _cover,
                  radius: 12,
                  child: Artwork(url: e.artworkUrl, title: e.title, size: art, radius: 12),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      e.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: text.titleMedium!.copyWith(color: p.fg, fontSize: 15.5, height: 1.3),
                    ),
                    _Lines(entry: e, size: 13, soft: p.fgSoft, gap: 2),
                    if (e.fraction case final fraction?) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(2),
                        child: SizedBox(
                          width: 120,
                          height: 3,
                          child: LinearProgressIndicator(value: fraction, color: p.link, backgroundColor: p.track),
                        ),
                      ),
                    ],
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Library's actions on a phone, where there's no sidebar: one white pill
/// holding New podcast and More. More holds the way to Downloads (counting
/// those under way, as the sidebar does), then, once there are shows, how
/// they're drawn and sorted.
final class _PhoneActions extends StatelessWidget {
  const _PhoneActions({required this.shows});
  final bool shows;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final library = Services.of(context).library;
    final downloading = library.unfinishedDownloads().length;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: p.panel,
        shape: StadiumBorder(side: BorderSide(color: p.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: IconTheme.merge(
          data: IconThemeData(color: p.fg, size: 22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              tooltip: 'New podcast',
              constraints: const BoxConstraints.tightFor(width: 42, height: 44),
              padding: EdgeInsets.zero,
              onPressed: () => unawaited(createPodcast(context)),
              icon: const GlyphIcon(Glyphs.plus),
            ),
            Dropdown(
              align: MenuAlign.end,
              items: [
                MenuEntry(
                  'Downloads',
                  icon: Glyphs.download,
                  count: downloading > 0 ? '$downloading' : null,
                  onPressed: () => unawaited(Navigator.of(context).push(pageRoute(const DownloadsPage(pushed: true)))),
                ),
                if (shows) ...[const MenuDivider(), ..._viewAndOrder(library)],
              ],
              builder: (context, menu) => MoreButton(menu: menu, tooltip: 'More', compact: true),
            ),
          ]),
        ),
      ),
    );
  }
}

/// A tile title's lines: two, unless it's one word, which would break mid-word
/// onto the second ("Mrwhosethebos", "s"). Cut short on one line, it reads.
int _titleLines(String title) => title.trim().contains(' ') ? 2 : 1;
