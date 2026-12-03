// Library: every show the listener follows, as covers, newest episode
// first, with how many episodes they haven't heard. The listener's
// Listenjar Cloud feeds are shows here like any other, each saying what its
// sync is doing, and one with nothing uploaded yet waits here too.
// Podcasts of the listener's own start here, and on phones the way to
// Downloads and Settings.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show Feed;
import 'cloud.dart';
import 'downloads_page.dart';
import 'features.dart' show asksYouTube;
import 'home_page.dart' show unplayedLabel;
import 'cloud_shows.dart' show feedOf, showOf;
import 'library.dart';
import 'links.dart' show kindLabel;
import 'marks.dart';
import 'menu.dart';
import 'settings_page.dart';
import 'shell.dart';
import 'show_page.dart';
import 'support.dart';
import 'sync.dart' show FeedPhase;
import 'theme.dart' as brand;
import 'ui.dart';
import 'zoom.dart';

final class LibraryPage extends StatelessWidget {
  const LibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final wide = MediaQuery.sizeOf(context).width >= wideWidth;
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.podcasts, s.feeds, s.account]),
      builder: (context, _) {
        final shows = s.library.podcasts;
        // A feed made on another device is a show here a moment later
        // (cloud_shows.dart); till then, its feed.
        final pending = [for (final f in s.feeds.feeds) if (!(showOf(s.library, f)?.followed ?? false)) f];
        final count = shows.length + pending.length;
        return PageBody(maxWidth: 1100, children: [
          pageTitle(context, 'Library', actions: [
            // A podcast of one's own is YouTube's videos, which a browser
            // never asks for.
            if (!wide)
              const _PhoneActions()
            else if (asksYouTube)
              TextButton.icon(
                style: brand.button(brand.Tone.quiet, brand.ButtonSize.sm),
                onPressed: () => unawaited(createPodcast(context)),
                icon: const GlyphIcon(Glyphs.plus, size: 18),
                label: const Text('New podcast'),
              ),
          ]),
          if (s.account.user != null && s.feeds.storageFull) ...[const SizedBox(height: 8), const StorageFullNotice(), const SizedBox(height: 16)],
          if (s.feeds.feedsError case final error? when s.account.user != null) ...[
            const SizedBox(height: 8),
            problem(context, failure('Couldn’t load your Listenjar podcasts', error, other: 'Sync again in Settings.'), error),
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
                    style: brand.button(brand.Tone.accent),
                    onPressed: () => Navigation.of(context).openSearch(youtube: false),
                    child: const Text('Find a podcast'),
                  ),
                ),
                TextButton(
                  style: brand.button(brand.Tone.quiet),
                  onPressed: () => importOpml(context),
                  child: const Text('Import from another app'),
                ),
              ],
            ),
          ] else ...[
            Text(
              '$count ${count == 1 ? 'show' : 'shows'}',
              style: Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.fgSoft),
            ),
            const SizedBox(height: 20),
            LayoutBuilder(
              builder: (context, box) {
                final columns = (box.maxWidth / 190).floor().clamp(2, 6);
                const gap = 20.0;
                final tile = (box.maxWidth - gap * (columns - 1)) / columns;
                return Wrap(spacing: gap, runSpacing: 26, children: [
                  for (final feed in pending) _feedTile(context, feed, tile),
                  for (final show in shows) _showTile(context, show, feedOf(s.feeds, show), tile),
                ]);
              },
            ),
          ],
        ]);
      },
    );
  }

  /// A show, saying what its sync is doing while it's in the listener's
  /// Cloud.
  Widget _showTile(BuildContext context, Podcast show, Feed? cloudFeed, double size) {
    final s = Services.of(context);
    final feed = cloudFeed != null && cloudFeed.inCloud ? cloudFeed : null;
    final sync = feed == null ? null : s.feeds.statusOf(feed);
    final status = feed == null ? null : feedTileStatus(feed, sync, playable: true);
    final unplayed = unplayedLabel(show);
    return _ShowTile(
      key: ValueKey('show ${show.id}'),
      title: show.title,
      artworkUrl: show.artworkUrl,
      size: size,
      count: unplayed,
      badge: show.isYouTube ? (Glyphs.video, 'YouTube') : null,
      semantics: '${show.title}${unplayed.isEmpty ? '' : ', $unplayed unplayed'}${status == null ? '' : ', ${status.$1}'}',
      subtitle: switch (status) {
        final st? => st,
        _ when s.podcasts.refreshing.contains(show.id) => ('Checking…', false),
        _ when s.podcasts.paused(show) => ('New videos paused', false),
        _ when show.refreshError != null && !s.podcasts.offline => ('Couldn’t refresh', true),
        _ when show.author.isNotEmpty => (show.author, false),
        _ when feed != null => (feed.source == null ? 'Your podcast' : kindLabel(feed.source!.kind), false),
        _ => (' ', false),
      },
      fraction: sync?.phase == FeedPhase.syncing ? sync?.fraction : null,
      onTap: (from) => _open(
        context,
        from,
        artwork: show.artworkUrl,
        title: show.title,
        page: ShowPage(podcastId: show.id),
      ),
    );
  }

  /// A Listenjar feed with no episode published yet.
  Widget _feedTile(BuildContext context, Feed feed, double size) {
    final sync = Services.of(context).feeds.statusOf(feed);
    final status = feedTileStatus(feed, sync, playable: false)!;
    return _ShowTile(
      key: ValueKey('feed ${feed.id}'),
      title: feed.title,
      artworkUrl: feed.imageUrl,
      size: size,
      count: '',
      badge: null,
      semantics: '${feed.title}, ${status.$1}',
      subtitle: status,
      fraction: sync?.phase == FeedPhase.syncing ? sync?.fraction : null,
      onTap: (from) => _open(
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

final class _ShowTile extends StatefulWidget {
  const _ShowTile({
    super.key,
    required this.title,
    required this.artworkUrl,
    required this.size,
    required this.count,
    required this.badge,
    required this.semantics,
    required this.subtitle,
    required this.fraction,
    required this.onTap,
  });
  final String title;
  final String? artworkUrl;
  final double size;

  /// Unplayed episodes, or empty.
  final String count;

  /// A single YouTube video kept as a show, rather than a podcast.
  final (Glyph, String)? badge;
  final String semantics;

  /// The line under the title, and whether it says something went wrong.
  final (String, bool) subtitle;

  /// How far the episode syncing now has got.
  final double? fraction;

  /// Opens the show, out of its cover.
  final void Function(GlobalKey<ZoomSourceState> from) onTap;

  @override
  State<_ShowTile> createState() => _ShowTileState();
}

final class _ShowTileState extends State<_ShowTile> {
  bool _hover = false;
  final _cover = GlobalKey<ZoomSourceState>();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final (subtitle, failed) = widget.subtitle;
    return SizedBox(
      width: widget.size,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: () => widget.onTap(_cover),
          child: Semantics(
            button: true,
            label: widget.semantics,
            excludeSemantics: true,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ZoomSource(
                key: _cover,
                child: AnimatedContainer(
                duration: brand.quick,
                curve: brand.easeOutExpo,
                transform: Matrix4.translationValues(0, _hover ? -3 : 0, 0),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [_hover ? brand.shadowFloat : brand.shadowSoft],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Stack(children: [
                    Artwork(url: widget.artworkUrl, title: widget.title, size: widget.size, radius: 18),
                    if (widget.count.isNotEmpty)
                      Positioned(
                        top: 10,
                        right: 10,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: brand.accent, borderRadius: BorderRadius.circular(99)),
                          child: Text(
                            widget.count,
                            style: text.labelSmall!.copyWith(color: brand.white, fontWeight: FontWeight.w700, fontFeatures: const [FontFeature.tabularFigures()]),
                          ),
                        ),
                      ),
                    if (widget.badge case (final icon, final label))
                      Positioned(
                        left: 10,
                        bottom: 10,
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(7, 3, 8, 3),
                          decoration: BoxDecoration(color: const Color(0xD90A0B0F), borderRadius: BorderRadius.circular(99)),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            GlyphIcon(icon, size: 12, color: brand.snow),
                            const SizedBox(width: 4),
                            Text(label, style: text.labelSmall!.copyWith(color: brand.snow, fontSize: 11, fontWeight: FontWeight.w600)),
                          ]),
                        ),
                      ),
                    if (widget.fraction case final fraction?)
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
              const SizedBox(height: 10),
              Text(widget.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(fontSize: 14.5, height: 1.25)),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodySmall!.copyWith(fontSize: 12.5, color: failed ? brand.danger : brand.fgSoft),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Library's actions on a phone, where there's no sidebar: one white pill
/// holding New podcast and More. More holds the ways to Downloads (counting
/// those under way, as the sidebar does), Settings and support.
final class _PhoneActions extends StatelessWidget {
  const _PhoneActions();

  @override
  Widget build(BuildContext context) {
    final downloading = Services.of(context).library.unfinishedDownloads().length;
    void open(Widget page) => unawaited(Navigator.of(context).push(pageRoute(page)));
    return DecoratedBox(
      decoration: const ShapeDecoration(
        color: brand.white,
        shape: StadiumBorder(side: BorderSide(color: brand.line)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: IconTheme.merge(
          data: const IconThemeData(color: brand.fg, size: 22),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (asksYouTube)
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
                MenuEntry('Downloads', icon: Glyphs.download, count: downloading > 0 ? '$downloading' : null, onPressed: () => open(const DownloadsPage(pushed: true))),
                MenuEntry('Settings', icon: Glyphs.gear, onPressed: () => open(const SettingsPage(pushed: true))),
                MenuEntry('Email support', icon: Glyphs.mail, onPressed: () => unawaited(contactSupport(context))),
              ],
              builder: (context, menu) => MoreButton(menu: menu, tooltip: 'More', compact: true),
            ),
          ]),
        ),
      ),
    );
  }
}
