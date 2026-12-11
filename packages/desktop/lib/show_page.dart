// A show, on its sleeve (sleeve.dart): its artwork, who makes it and what
// it's about, play, Follow, and every episode, newest first (a serial show's
// in order), filtered to the unplayed or the downloaded and searchable by
// title and show notes. Opened
// from the library, search or an episode; a show looked at from search is
// in the library unfollowed until the listener follows it. A YouTube
// playlist or channel looked at lists its videos as the listener scrolls
// (youtube_listing.dart), with no searching or filtering what hasn't been
// listed. A channel has tabs (channel_tabs.dart), to its playlists too; a
// playlist leads to its channel. A single video has a page of its own
// (video_page.dart). A podcast of the
// listener's own has YouTube's search at its top, to fill it from
// (own_search.dart). Every show opens here,
// whatever the plan. On a plan with the Cloud, a YouTube playlist, channel
// or podcast of the listener's own goes in their Cloud or not, and is the
// same show either way: a Cloud circle beside its follow tick says which and
// changes it, and in the Cloud its page also says how its uploads go
// (hosted_feed.dart). A feed made on another device that isn't a show here
// yet opens by its feed.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'addresses.dart' show sharedShowAddress;
import 'artwork.dart' show UnreadablePicture, artworkExtensions;
import 'backend/api.dart' show Feed, FeedVisibility, SourceKind;
import 'channel_tabs.dart';
import 'cloud.dart' show StorageFullNotice, addOlderEpisodes, confirm, failure, listenIn, podcastApps, startsLate, takeOutOfCloud;
import 'cloud_shows.dart' show feedOf, removeOwnVideo, showOf;
import 'features.dart';
import 'free_plan.dart';
import 'hosted_feed.dart';
import 'keys.dart';
import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'net.dart';
import 'own_search.dart';
import 'podcast_apps.dart' show PodcastApp;
import 'plans.dart' show hasCloud, showPlans;
import 'settings_page.dart' show SettingsPane;
import 'shared_links.dart' show OwnPodcast, followChoices, followShow, openChannelOfShow, putInCloud;
import 'sync.dart' show PlanLimit;
import 'shell.dart';
import 'sleeve.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'video_page.dart';
import 'youtube.dart' show ChannelPage, SearchResult, VideoPage;
import 'youtube_listing.dart';
import 'youtube_results.dart';

final _log = Logger('show');

/// The page of the YouTube video, playlist or channel [link]: at once when
/// the library has it, or search [found] enough of it. [owner] is the
/// channel whose page lists a playlist.
Widget youtubePage(BuildContext context, YouTubeLink link, {SearchResult? found, ({String id, String name})? owner, Duration? startAt}) {
  final to = pageOf(link);
  final show = Services.of(context).podcasts.openYouTubeNow(to, found: found, owner: owner);
  return show == null ? ShowPage.youtube(link: to, startAt: startAt) : ShowPage(podcastId: show.id, tab: to.tab, startAt: startAt);
}

final class ShowPage extends StatefulWidget {
  const ShowPage({super.key, required int this.podcastId, this.tab, this.startAt}) : feedId = null, link = null;

  /// A Listenjar feed made on another device that isn't a show here yet:
  /// its page, which becomes the show's once it is (cloud_shows.dart).
  const ShowPage.feed({super.key, required String this.feedId}) : podcastId = null, link = null, tab = null, startAt = null;

  /// A YouTube link only YouTube knows what it is, a video's or a channel's
  /// by its @handle: its page, which becomes the show's once YouTube says.
  ShowPage.youtube({super.key, required YouTubeLink this.link, this.startAt}) : podcastId = null, feedId = null, tab = link.tab;

  final int? podcastId;
  final String? feedId;
  final YouTubeLink? link;

  /// The tab of a channel's page to open on.
  final ChannelTab? tab;

  /// Optional start timestamp (`?t=`) for a shared video link.
  final Duration? startAt;

  @override
  State<ShowPage> createState() => _ShowPageState();
}

final class _ShowPageState extends State<ShowPage> {
  EpisodeFilter _filter = EpisodeFilter.all;
  /// Until the listener picks: a serial show from its first episode (a
  /// YouTube playlist from its top), any other from the newest.
  bool? _oldestFirst;
  bool _firstFirst(Podcast show) => _oldestFirst ?? show.serial;
  bool _aboutOpen = false;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();

  /// The show [ShowPage.link] turned out to be, or why YouTube didn't say.
  int? _linked;
  Object? _linkFailed;

  /// What YouTube said of the video [ShowPage.link] is.
  VideoPage? _video;

  /// A channel's page: what YouTube says of it, and the tab it's on, until
  /// the listener picks the first there is.
  ChannelTabs? _channel;
  ChannelPage? _channelSaid;
  late ChannelTab? _tab = widget.tab;
  final _life = CancellationToken();

  /// The videos of a playlist or channel not followed, as they list.
  YouTubeListing? _listing;

  /// The podcast apps this device can open the feed in, for "Listen in".
  List<PodcastApp> _apps = const [];

  /// YouTube, searched from a podcast of the listener's own.
  final _youtubeField = TextEditingController();
  final _youtubeFocus = FocusNode();
  late final _youtube = YouTubeSearch(Services.of(context).youtube);

  /// While a podcast of the listener's own is going public or private.
  bool _changingVisibility = false;

  @override
  void initState() {
    super.initState();
    if (listenInOtherApps) {
      unawaited(podcastApps.then((apps) {
        if (mounted) setState(() => _apps = apps);
      }));
    }
    if (widget.link case final link?) unawaited(_open(link));
    _youtubeFocus.addListener(_changed);
  }

  Future<void> _open(YouTubeLink link) async {
    setState(() => _linkFailed = null);
    try {
      final token = _life.merge(TimeoutCancellationToken(const Duration(seconds: 30)));
      final podcasts = Services.of(context).podcasts;
      if (link.kind == SourceKind.video) {
        _video = await podcasts.videoPage(link.id, token);
        if (_video!.title != null) _linked = podcasts.keepVideo(link, _video!).podcastId;
      } else {
        final (show, page) = await podcasts.openChannel(link, token);
        _channelSaid = page;
        _linked = show.id;
      }
      if (mounted) setState(() {});
    } catch (e) {
      if (mounted) setState(() => _linkFailed = e is CancelledException ? 'YouTube took too long to answer' : e);
    }
  }

  /// [show]'s listing while it's a playlist or channel only looked at.
  YouTubeListing? _listingFor(Podcast? show) {
    final looking = show != null && show.kind == PodcastKind.youtubeFeed && !show.followed ? show : null;
    if (looking?.id == _listing?.podcast) return _listing;
    _listing?.dispose();
    final s = Services.of(context);
    _listing = looking == null
      ? null
      : (YouTubeListing(s.library, s.youtube, looking.id, parseYouTubeLink(looking.feedUrl)!)..addListener(_changed));
    return _listing;
  }

  /// [show]'s tabs, if it's a YouTube channel.
  ChannelTabs? _channelFor(Podcast? show) {
    final channel = show != null && show.isChannel ? show : null;
    if (channel?.id == _channel?.podcast) return _channel;
    _channel?.dispose();
    _opened.clear();
    final s = Services.of(context);
    _channel = channel == null
      ? null
      : (ChannelTabs(s.library, s.podcasts, s.youtube, channel.id, page: _channelSaid)..addListener(_changed));
    return _channel;
  }

  /// The tab [channel]'s page is on. One that YouTube says isn't there, as a
  /// link may name, gives way to the first there is.
  ChannelTab _tabOf(ChannelTabs channel) {
    final tabs = channel.tabs;
    if (tabs == null && channel.error != null) return ChannelTab.videos;
    final tab = tabs == null || tabs.isEmpty || tabs.contains(_tab) ? _tab ?? ChannelTab.videos : tabs.first;
    if (tabs != null && !_opened.contains(tab)) {
      _opened.add(tab);
      // Not while the page is being built.
      unawaited(Future<void>.delayed(Duration.zero).then((_) {
        if (mounted && channel == _channel) channel.open(tab);
      }));
    }
    return tab;
  }

  final _opened = <ChannelTab>{};

  /// Whose playlist this is, where its own page on YouTube doesn't say, and
  /// the show it was asked of.
  ({String id, String name})? _owner;
  int? _ownerAsked;

  /// Asks whose playlist [show] is, once its [listing] didn't tell.
  void _askOwner(Podcast? show, YouTubeListing? listing) {
    if (show == null || show.id == _ownerAsked || show.source?.kind != SourceKind.playlist || _namesOwner(show)) return;
    if (listing != null && (listing.loading || listing.shown == 0)) return;
    _ownerAsked = show.id;
    final podcasts = Services.of(context).podcasts;
    unawaited(() async {
      // Not while the page is being built.
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      try {
        _owner = await podcasts.ownerOf(show, _life.merge(TimeoutCancellationToken(const Duration(seconds: 30))));
      } catch (e) {
        if (!_life.isCancelled) _log.info('Couldn’t ask whose playlist show ${show.id} is', e);
      }
      _changed();
    }());
  }

  static bool _namesOwner(Podcast show) => show.author.isNotEmpty && show.author != kindLabel(show.source!.kind);

  void _changed() {
    if (mounted) setState(() {});
  }

  /// The show and how many of its videos were asked about.
  (int, int)? _storedAsked;

  /// Asks which of [episodes]' videos Listenjar stores, so they play from
  /// there: once as [show] opens, and again as more list.
  void _askStored(Podcast? show, List<PodcastEpisode> episodes) {
    if (show == null) return;
    final videos = [for (final e in episodes.take(500)) if (e.youtubeId case final id?) youTubeVideoUrl(id)];
    if (videos.isEmpty || _storedAsked == (show.id, videos.length)) return;
    _storedAsked = (show.id, videos.length);
    Services.of(context).stored.ask(videos);
  }

  @override
  void dispose() {
    _life.cancel();
    _listing?.dispose();
    _channel?.dispose();
    _query.dispose();
    _queryFocus.dispose();
    _youtubeField.dispose();
    _youtubeFocus.dispose();
    _youtube.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.podcasts, s.feeds, s.account, _youtube]),
      builder: (context, _) {
        if (widget.link case final link? when _linked == null) return _opening(context, link);
        final byFeed = s.feeds.feeds.where((f) => f.id == widget.feedId).firstOrNull;
        final show = switch (widget.podcastId ?? _linked) {
          final id? => s.library.podcast(id),
          null => byFeed == null ? null : showOf(s.library, byFeed),
        };
        final feed = show == null ? byFeed : feedOf(s.feeds, show);
        final feedId = feed?.id ?? widget.feedId;
        if (show == null && feed == null) {
          return PageBody(children: [
            backButton(context, 'Back'),
            const EmptyState(title: 'This show is gone', body: 'It was removed from your library.'),
          ]);
        }
        if (show != null && show.isYouTube) return Shown(show: show.id, child: VideoSleeve(show: show, said: _video, startAt: widget.startAt));
        final own = show?.isOwn ?? feed!.source == null;
        final searching = own && _youtube.query.isNotEmpty;
        final listing = _listingFor(show);
        _askOwner(show, listing);
        final channel = _channelFor(show);
        final tab = channel == null ? ChannelTab.videos : _tabOf(channel);
        final tabs = channel?.tabs;
        final all = show == null
          ? const <PodcastEpisode>[]
          : s.library.episodes(show.id, filter: _filter, oldestFirst: _firstFirst(show), query: _query.text);
        final episodes = listing == null ? all : all.take(listing.shown).toList();
        _askStored(show, episodes);
        final query = _query.text.trim();
        const p = brand.Palette.ink;
        final page = SleevePage(
          artwork: feed?.imageUrl ?? show?.artworkUrl,
          title: show?.title ?? feed!.title,
          info: _info(context, show, feed, own, listed: listing == null ? null : episodes),
          actions: [
            // Share the canonical listenjar.com podcast page (private custom
            // podcasts stay unshareable until made public).
            if ((own ? feed?.pageUrl : (show == null ? null : sharedShowAddress(context, show, tab: channel != null && tab != ChannelTab.videos ? tab : null)) == null ? null : shareUrl(sharedShowAddress(context, show!, tab: channel != null && tab != ChannelTab.videos ? tab : null)!)) case final link?)
              Builder(
                builder: (context) => GlassIcon(
                  icon: Glyphs.share,
                  tooltip: own ? 'Share its page' : 'Share',
                  size: 21,
                  onPressed: () => unawaited(shareLink(context, link, title: show?.title ?? feed!.title)),
                ),
              ),
            glassMore(_menu(context, show, feed, own, channel != null && tab != ChannelTab.videos ? tab : null)),
          ],
          rows: switch (tab) {
            ChannelTab.videos => _rows(context, show, own, episodes, listing),
            ChannelTab.shorts || ChannelTab.live => _tabRows(context, channel!.videos(tab), tab),
            ChannelTab.playlists || ChannelTab.releases => _playlistRows(context, show!, channel!.playlists(tab), tab),
          },
          field: !own ? null : OwnSearchField(search: _youtube, field: _youtubeField, focus: _youtubeFocus),
          typing: own && (searching || _youtubeFocus.hasFocus),
          results: !searching ? null : OwnSearchResults(
            search: _youtube,
            title: show?.title ?? feed!.title,
            own: switch ((show, feed)) {
              (final show?, _) when show.isOwn => OwnPodcast.show(show),
              (_, final feed?) => OwnPodcast.feed(feed),
              _ => null,
            },
            has: {
              if (show != null)
                for (final e in s.library.episodes(show.id)) if (e.link case final link?) canonicalSourceUrl(link),
            },
            onDone: _doneSearching,
          ),
          children: [
            if (kIsWeb) const WebAppInstallNudge(),
            if (feed != null && feed.inCloud && s.feeds.storageFull) ...[const StorageFullNotice(), const SizedBox(height: 16)],
            if (show != null && s.podcasts.paused(show)) ...[
              _paused(context),
              const SizedBox(height: 16),
            ] else if (show?.refreshError case final error? when !s.podcasts.offline) ...[
              problem(context, 'Couldn’t refresh this show: $error', error),
              const SizedBox(height: 16),
            ],
            // One tab is the page itself.
            if (channel != null && (tabs == null ? channel.error == null : tabs.length > 1)) ...[
              ChannelTabBar(tabs: tabs, chosen: tab, onChanged: (tab) => setState(() => _tab = tab)),
              const SizedBox(height: 16),
            ],
            if (tab == ChannelTab.videos && show != null && listing == null) ...[
              _toolbar(context, show, episodes),
              const SizedBox(height: 12),
            ],
            if (tab == ChannelTab.videos && episodes.isEmpty && listing == null && !(show != null && _listingWhole(show)))
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Text(
                  switch (_filter) {
                    _ when query.isNotEmpty => switch (_filter) {
                      EpisodeFilter.all => 'No episodes match “$query”.',
                      EpisodeFilter.unplayed => 'No unplayed episodes match “$query”.',
                      EpisodeFilter.downloaded => 'No downloaded episodes match “$query”.',
                    },
                    EpisodeFilter.all when own => 'No videos here yet. Search YouTube above, or paste a link, to add some.',
                    EpisodeFilter.all when show?.kind == PodcastKind.youtubeFeed => 'No videos here yet.',
                    EpisodeFilter.all when show == null => 'Its videos arrive here in a moment.',
                    EpisodeFilter.all => 'This RSS feed lists no episodes with audio.',
                    EpisodeFilter.unplayed => 'You’ve heard every episode.',
                    EpisodeFilter.downloaded => 'No episodes downloaded.',
                  },
                  style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft),
                ),
              )
          ],
        );
        // Back leaves the results first.
        final backed = PopScope(
          canPop: !searching,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) _doneSearching();
          },
          child: page,
        );
        final ordered = show == null ? backed : ShowOrder(oldestFirst: _firstFirst(show), child: backed);
        return show == null && feedId == null ? ordered : Shown(show: show?.id, feed: feedId, child: ordered);
      },
    );
  }

  void _doneSearching() {
    _youtubeField.clear();
    _youtubeFocus.unfocus();
    unawaited(_youtube.ask(''));
  }

  /// Whether [show], just followed, is having its whole listing read.
  bool _listingWhole(Podcast show) =>
    show.kind == PodcastKind.youtubeFeed && show.refreshedAt == null && Services.of(context).podcasts.refreshing.contains(show.id);

  /// The episodes, each row built as it scrolls into view. Near the end of
  /// what's listed of a playlist or channel looked at, the next page loads.
  Widget _rows(BuildContext context, Podcast? show, bool own, List<PodcastEpisode> episodes, YouTubeListing? listing) {
    const p = brand.Palette.ink;
    final coming = listing != null
      ? !listing.ended && listing.error == null
      : show != null && _listingWhole(show) && _filter == EpisodeFilter.all && _query.text.isEmpty;
    final skeletons = episodeSkeletons(!coming ? 0 : episodes.isEmpty ? 8 : 3);
    final count = episodes.length + skeletons.length;
    return SliverMainAxisGroup(slivers: [
      if (count > 0)
        sliverRowsPanel(
          count: count,
          indexOf: (key) => switch (key) {
            ValueKey<int>(value: final id) => switch (episodes.indexWhere((e) => e.id == id)) {
              -1 => null,
              final i => i,
            },
            _ => null,
          },
          row: (context, i) {
            if (i >= episodes.length - (episodes.length ~/ 4).clamp(0, _ahead)) unawaited(listing?.more());
            if (i >= episodes.length) return skeletons[i - episodes.length];
            final e = episodes[i];
            return EpisodeRow(
              key: ValueKey(e.id),
              episode: e,
              thumbnail: true,
              trailing: !own || show == null ? null : IconButton(
                tooltip: 'Remove episode',
                onPressed: () => unawaited(_removeVideo(context, show, e)),
                icon: GlyphIcon(Glyphs.close, size: 17, color: p.fgFaint),
              ),
            );
          },
        ),
      if (listing?.error case final error?)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: episodes.isEmpty ? 0 : 16),
            child: _listFailed(context, error, episodes.isEmpty ? 'Couldn’t list its videos' : 'Couldn’t list more videos', () => unawaited(listing!.retry())),
          ),
        )
      else if (listing != null && listing.ended && episodes.isEmpty)
        SliverToBoxAdapter(
          child: Text('No videos here yet.', style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.snowSoft)),
        ),
    ]);
  }

  /// Removes [episode] from [show], a podcast of the listener's own, on
  /// every device.
  Future<void> _removeVideo(BuildContext context, Podcast show, PodcastEpisode episode) async {
    final s = Services.of(context);
    try {
      await removeOwnVideo(s.feeds, s.library, show, episode);
    } catch (e) {
      if (context.mounted) tell(context, failure('Couldn’t remove that episode', e, other: 'Try again.'));
    }
  }

  /// A channel's Shorts or live streams, as [listing] comes to them.
  Widget _tabRows(BuildContext context, YouTubeListing? listing, ChannelTab tab) {
    final library = Services.of(context).library;
    final show = listing == null ? null : library.podcast(listing.podcast);
    return _rows(context, show, false, show == null ? const [] : library.episodes(show.id).take(listing!.shown).toList(), listing);
  }

  /// A channel's playlists or releases, as [listing] comes to them.
  Widget _playlistRows(BuildContext context, Podcast show, PlaylistListing? listing, ChannelTab tab) {
    final owner = (id: show.source!.id, name: show.title);
    final playlists = listing?.playlists ?? const <SearchResult>[];
    final coming = listing == null || !listing.ended && listing.error == null;
    final what = tab == ChannelTab.releases ? 'releases' : 'playlists';
    return SliverMainAxisGroup(slivers: [
      if (playlists.isNotEmpty)
        sliverRowsPanel(
          count: playlists.length,
          row: (context, i) {
            if (i >= playlists.length - 12) unawaited(listing!.more());
            final found = playlists[i];
            return LayoutBuilder(
              builder: (context, box) => ResultRow(
                onTap: () => unawaited(Navigator.of(context).push(pageRoute(youtubePage(context, parseYouTubeLink(found.url)!, found: found, owner: owner)))),
                leading: ResultThumbnail(result: found, width: box.maxWidth < compactRow ? 120 : 160),
                title: found.title,
                subtitle: [if (found.podcast) 'Podcast', ...found.details].join(' · '),
                trailing: const GlyphIcon(Glyphs.chevronRight, size: 20, color: brand.snowSoft),
              ),
            );
          },
        ),
      if (listing?.error case final error?)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: playlists.isEmpty ? 0 : 16),
            child: _listFailed(context, error, playlists.isEmpty ? 'Couldn’t list its $what' : 'Couldn’t list more $what', () => unawaited(listing!.retry())),
          ),
        )
      else if (coming)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: playlists.isEmpty ? 0 : 12),
            child: ResultsSkeleton(rows: playlists.isEmpty ? 5 : 2, shape: ResultShape.frame),
          ),
        )
      else if (playlists.isEmpty)
        SliverToBoxAdapter(child: Text('No $what here yet.', style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.snowSoft))),
    ]);
  }

  /// How many rows from the end, at most, the next page is asked for:
  /// YouTube takes about half a second over it. A quarter of the rows,
  /// before that, so a channel's tab opened on the few that fill the screen
  /// waits for the listener to scroll.
  static const _ahead = 40;

  Widget _listFailed(BuildContext context, Object error, String message, VoidCallback retry) => Row(children: [
    Expanded(child: problem(context, unreachable(error) ? '$message: YouTube didn’t answer.' : '$message.', error)),
    const SizedBox(width: 8),
    TextButton(style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm), onPressed: retry, child: const Text('Try again')),
  ]);

  /// A video, or a channel by its @handle, while YouTube says which it is.
  Widget _opening(BuildContext context, YouTubeLink link) {
    if (link.kind == SourceKind.video) {
      return VideoOpening(
        link: link,
        unavailable: _video?.unavailable ?? (_video == null ? null : 'This video isn’t available'),
        error: switch (_linkFailed) {
          final error? => _listFailed(context, error, 'Couldn’t open this video', () => unawaited(_open(link))),
          null => null,
        },
      );
    }
    final wide = MediaQuery.sizeOf(context).width >= wideWidth;
    final handle = Uri.decodeComponent(link.id);
    return SleevePage(
      artwork: null,
      title: handle.replaceFirst('@', ''),
      info: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(
          kindLabel(link.kind),
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.snowSoft, fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
        ),
        const SizedBox(height: 6),
        Text(
          handle,
          style: Theme.of(context).textTheme.headlineMedium!.copyWith(color: brand.snow, fontSize: wide ? 40 : 28, height: wide ? 1.08 : 1.1),
        ),
      ]),
      rows: _linkFailed != null ? null : Builder(builder: (context) {
        final rows = episodeSkeletons(8);
        return sliverRowsPanel(count: rows.length, row: (_, i) => rows[i]);
      }),
      children: [
        if (_linkFailed case final error?) _listFailed(context, error, 'Couldn’t open this channel', () => unawaited(_open(link))),
      ],
    );
  }

  /// A playlist or channel here without a plan: what it has plays one
  /// episode at a time, and new videos wait until there's a plan again.
  Widget _paused(BuildContext context) {
    final signedIn = Services.of(context).account.user != null;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
      decoration: BoxDecoration(color: brand.inkTile, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        const GlyphIcon(Glyphs.pauseCircle, size: 18, color: brand.accentLight),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            'New videos are paused: following playlists and channels takes a plan. Episodes here still play, one at a time.',
            style: Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.snow),
          ),
        ),
        const SizedBox(width: 8),
        TextButton(
          style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
          onPressed: signedIn
            ? () => unawaited(showPlans(context, title: 'Keep getting new videos'))
            : () => Navigation.of(context).openSettings(SettingsPane.account),
          child: Text(signedIn ? 'See plans' : 'Sign in'),
        ),
      ]),
    );
  }

  /// What sits under the hero (beside the artwork on a wide window): who
  /// makes it, its title, play and the show's actions, and what it's about.
  /// [feed] is the show's Listenjar feed, when it has one; [show] is null
  /// for a feed with nothing uploaded yet. [listed] are the videos so far of
  /// a playlist or channel looked at.
  Widget _info(BuildContext context, Podcast? show, Feed? feed, bool own, {List<PodcastEpisode>? listed}) {
    final s = Services.of(context);
    final text = Theme.of(context).textTheme;
    final wide = MediaQuery.sizeOf(context).width >= wideWidth;
    final about = (show?.description ?? '').replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
    // A serial show plays on from its first unplayed episode.
    final newest = listed != null
      ? listed.where((e) => !e.played).firstOrNull ?? listed.firstOrNull
      : show == null
      ? null
      : s.library.episodes(show.id, filter: EpisodeFilter.unplayed, oldestFirst: show.serial).firstOrNull ??
        s.library.episodes(show.id, oldestFirst: show.serial).firstOrNull;
    final refreshing = show != null && s.podcasts.refreshing.contains(show.id);
    // Signed out, a podcast of the listener's own stays and plays, but its
    // feed isn't there to manage.
    final note = own && show?.cloudFeedId != null && s.account.user == null
      ? 'Sign in, in Settings, to change it on all your devices.'
      : null;
    final cloud = hasCloud(s.account.user);
    final inCloud = feed?.inCloud ?? false;
    final author = switch (show) {
      _ when own => 'Podcast of your own',
      // A channel is its own author.
      Podcast(kind: PodcastKind.youtubeFeed, :final author, :final title, isChannel: true) when author == title =>
        kindLabel(SourceKind.channel),
      Podcast(source: YouTubeLink(kind: SourceKind.playlist)) when !_namesOwner(show) && show.id == _ownerAsked && _owner != null => _owner!.name,
      _ => show?.author ?? '',
    };
    // Whose playlist it is, or video Listenjar hosts.
    final owned = show != null && switch (show.source) {
      YouTubeLink(kind: SourceKind.channel) || null => false,
      YouTubeLink(:final kind) => author.isNotEmpty && author != kindLabel(kind),
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (owned)
        SleeveLink(label: author, onPressed: () => unawaited(openChannelOfShow(context, show)))
      else if (author.isNotEmpty) ...[
        Text(
          author,
          style: text.bodyMedium!.copyWith(color: brand.snowSoft, fontSize: 14, fontWeight: FontWeight.w600, height: 1.3),
        ),
        const SizedBox(height: 6),
      ],
      Text(
        show?.title ?? feed!.title,
        style: text.headlineMedium!.copyWith(color: brand.snow, fontSize: wide ? 40 : 28, height: wide ? 1.08 : 1.1),
      ),
      const SizedBox(height: 20),
      Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (newest != null) PlayPill(episode: newest),
        if (own)
          SleeveCircle(
            icon: Glyphs.plus,
            tooltip: 'Add videos',
            onPressed: _youtubeFocus.requestFocus,
          )
        else if (show == null)
          const SizedBox.shrink()
        else if (show.followed)
          SleeveCircle(
            icon: Glyphs.check,
            tooltip: 'Following · Unfollow',
            onPressed: () => unawaited(removeShow(context, show, feed)),
          )
        else if (show.kind == PodcastKind.youtubeFeed && cloud)
          Dropdown(
            tone: MenuTone.ink,
            items: followChoices(({required inCloud}) => unawaited(followShow(context, show, inCloud: inCloud))),
            builder: (context, menu) => SleeveCircle(icon: Glyphs.plus, tooltip: 'Follow', onPressed: menu.toggle),
          )
        else
          SleeveCircle(
            icon: Glyphs.plus,
            tooltip: 'Follow',
            onPressed: () => unawaited(followShow(context, show)),
          ),
        // In the Cloud or not, beside following: filled while it is.
        if (show != null && show.followed && (show.isOwn ? feed != null : show.kind == PodcastKind.youtubeFeed) && (inCloud || cloud))
          SleeveCircle(
            icon: inCloud ? Glyphs.cloudFilled : Glyphs.cloud,
            tooltip: inCloud ? 'In your Cloud · Remove' : 'Put in your Cloud',
            onPressed: inCloud ? () => unawaited(takeOutOfCloud(context, feed!)) : () => unawaited(putInCloud(context, show, feed)),
          ),
        if (listed == null && (show?.refreshes ?? false))
          SleeveCircle(
            icon: Glyphs.sync,
            tooltip: 'Check for new episodes',
            busy: refreshing,
            onPressed: () => unawaited(s.podcasts.refresh(show!)),
          ),
      ]),
      if (s.podcasts.offline) ...[
        const SizedBox(height: 16),
        const OfflineLine(),
      ] else if (feed != null && inCloud) ...[
        const SizedBox(height: 16),
        FeedSyncLine(feed: feed),
      ] else if (show != null && show.followed && show.kind == PodcastKind.youtubeFeed && show.refreshedAt != null) ...[
        const SizedBox(height: 16),
        _CheckedLine(show: show),
      ],
      if (!s.podcasts.offline && show != null && show.followed && (show.isOwn ? feed != null : show.kind == PodcastKind.youtubeFeed) && (inCloud || cloud)) ...[
        const SizedBox(height: 10),
        _feedLine(context, show, feed),
      ],
      if (own && feed != null) ...[
        const SizedBox(height: 10),
        _visibilityLine(context, feed),
      ],
      if (note != null) ...[
        const SizedBox(height: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Text(note, style: text.bodySmall!.copyWith(color: brand.snowSoft)),
        ),
      ],
      if (about.isNotEmpty) ...[
        const SizedBox(height: 16),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: GestureDetector(
            onTap: () => setState(() => _aboutOpen = !_aboutOpen),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: brand.easeOutExpo,
                alignment: Alignment.topCenter,
                child: Text(
                  about,
                  maxLines: _aboutOpen ? null : 3,
                  overflow: _aboutOpen ? null : TextOverflow.ellipsis,
                  style: text.bodyMedium!.copyWith(color: brand.snowSoft),
                ),
              ),
            ),
          ),
        ),
      ],
    ]);
  }

  /// The show's more menu, in the glass cluster at the top right.
  List<Widget> _menu(BuildContext context, Podcast? show, Feed? feed, bool own, [ChannelTab? tab]) {
    final s = Services.of(context);
    final link = feed?.source?.url ?? show?.link;
    final youtube = switch (Uri.tryParse(link ?? '')?.host) {
      final host? => host == 'youtu.be' || host == 'youtube.com' || host.endsWith('.youtube.com'),
      null => false,
    };
    final address = show == null ? null : sharedShowAddress(context, show, tab: tab);
    return [
      if (show != null && show.followed && show.kind == PodcastKind.rss) ...[
        MenuEntry(
          'Download new episodes',
          checked: show.autoDownload,
          onPressed: () => s.library.setAutoDownload(show.id, !show.autoDownload),
        ),
        const MenuDivider(),
      ],
      if (own) ...[
        MenuEntry('Change artwork', icon: Glyphs.image, onPressed: () {
          unawaited(feed != null ? _uploadArtwork(context, feed) : _pickArtwork(context, show!));
        }),
        const MenuDivider(),
      ],
      if (own && feed != null) ...[
        const MenuHeader('Page on listenjar.com'),
        MenuEntry(
          'Public',
          checked: feed.visibility == FeedVisibility.public,
          onPressed: _changingVisibility ? null : () => unawaited(_setVisibility(
            context,
            feed,
            feed.visibility == FeedVisibility.public ? FeedVisibility.private : FeedVisibility.public,
          )),
        ),
        if (feed.pageUrl case final url?) ...[
          MenuEntry('Copy page link', icon: Glyphs.link, onPressed: () => unawaited(copyText(context, url, 'Page link copied.'))),
          MenuEntry('Open page', icon: Glyphs.external, onPressed: () {
            unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication));
          }),
        ],
        const MenuDivider(),
      ],
      if (show != null && _listing == null) ...[
        MenuEntry('Mark all as played', icon: Glyphs.checkDouble, onPressed: () => s.library.setAllPlayed(show.id, true)),
        MenuEntry('Mark all as unplayed', icon: Glyphs.rewind, onPressed: () => s.library.setAllPlayed(show.id, false)),
        MenuEntry('Add unplayed to Up Next', icon: Glyphs.queueAdd, onPressed: () {
          unawaited(queueEpisodes(context, s.library.episodes(show.id, filter: EpisodeFilter.unplayed, oldestFirst: true)));
        }),
        if (show.kind == PodcastKind.rss && feed == null && !show.feedUrl.startsWith('listenjar:public/'))
          MenuEntry('Copy RSS feed link', icon: Glyphs.link, onPressed: () => unawaited(copyText(context, show.feedUrl, 'RSS feed link copied.'))),
      ],
      // The canonical listenjar.com link.
      if (address != null)
        MenuEntry(own ? 'Copy link' : 'Copy page link', icon: Glyphs.link, onPressed: () => unawaited(copyText(context, shareUrl(address), 'Page link copied.'))),
      if (link case final link? when !own && (Uri.tryParse(link)?.hasScheme ?? false)) ...[
        if (youtube || feed?.source != null || (show?.fromYouTube ?? false))
          MenuEntry('Copy YouTube link', icon: Glyphs.link, onPressed: () => unawaited(copyText(context, link, 'YouTube link copied.'))),
        MenuEntry(youtube || feed?.source != null || (show?.fromYouTube ?? false) ? 'Open on YouTube' : 'Open website', icon: Glyphs.external, onPressed: () {
          unawaited(launchUrl(Uri.parse(link), mode: LaunchMode.externalApplication));
        }),
      ],
      if (feed != null && feed.inCloud) ...[
        MenuEntry('Sync now', icon: Glyphs.sync, onPressed: s.feeds.loading ? null : s.feeds.syncNow),
        const MenuDivider(),
        ...listenIn(context, feed, _apps),
      ] else if (show != null && show.followed && hasCloud(s.account.user) && (show.isOwn ? feed != null : show.kind == PodcastKind.youtubeFeed)) ...[
        // Out of the Cloud it has no feed: the same group says how to get one.
        const MenuDivider(),
        const MenuHeader('RSS feed link'),
        MenuEntry('Put in Cloud to get one', icon: Glyphs.cloud, onPressed: () => unawaited(putInCloud(context, show, feed))),
      ],
      if (show != null && show.followed) ...[
        const MenuDivider(),
        if (feed != null && startsLate(feed))
          MenuEntry('Add older episodes', icon: Glyphs.clock, onPressed: () => unawaited(addOlderEpisodes(context, feed))),
        if (feed != null && feed.inCloud)
          MenuEntry('Remove from Cloud', icon: Glyphs.cloudOff, onPressed: () => unawaited(takeOutOfCloud(context, feed))),
        MenuEntry(
          show.isOwn ? 'Delete podcast' : show.isYouTube ? 'Remove' : 'Unfollow',
          icon: Glyphs.minusCircle,
          danger: true,
          onPressed: () => unawaited(removeShow(context, show, feed)),
        ),
      ],
    ];
  }

  /// The show's RSS feed link, for another podcast app, and the one step from
  /// here: copy it, or, out of the Cloud, put the show in, since only a show
  /// in the Cloud has one. In the Cloud, it waits for its first episode.
  Widget _feedLine(BuildContext context, Podcast show, Feed? feed) {
    final text = Theme.of(context).textTheme;
    final inCloud = feed?.inCloud ?? false;
    final rss = inCloud ? feed?.rssUrl : null;
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        GlyphIcon(Glyphs.link, size: 15, color: rss != null ? brand.accentLight : brand.snowSoft),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            !inCloud
              ? 'No RSS feed link until it’s in your Cloud'
              : rss == null
                ? 'Its RSS feed link is ready once the first episode is uploaded'
                : 'Has an audio RSS feed for any podcast app',
            style: text.bodySmall!.copyWith(color: brand.snowSoft),
          ),
        ),
      ]),
      if (!inCloud)
        TextButton(
          style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
          onPressed: () => unawaited(putInCloud(context, show, feed)),
          child: const Text('Put in Cloud'),
        )
      else if (rss != null)
        TextButton(
          style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
          onPressed: () => unawaited(copyText(context, rss, 'RSS feed link copied. Add it to your podcast app as a podcast by URL.')),
          child: const Text('Copy RSS feed link'),
        ),
    ]);
  }

  /// Whether a podcast of the listener's own has a page on listenjar.com,
  /// and the one step from here: make it public, or copy its link.
  Widget _visibilityLine(BuildContext context, Feed feed) {
    final text = Theme.of(context).textTheme;
    final public = feed.visibility == FeedVisibility.public;
    final url = feed.pageUrl;
    return Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        GlyphIcon(public ? Glyphs.globe : Glyphs.lock, size: 15, color: public ? brand.accentLight : brand.snowSoft),
        const SizedBox(width: 8),
        Text(
          public ? 'Public: anyone with the link can listen on listenjar.com' : 'Private: no page on listenjar.com',
          style: text.bodySmall!.copyWith(color: brand.snowSoft),
        ),
      ]),
      TextButton(
        style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm),
        onPressed: _changingVisibility
          ? null
          : switch (url) {
              final url? when public => () => unawaited(copyText(context, url, 'Page link copied.')),
              _ => () => unawaited(_setVisibility(context, feed, FeedVisibility.public)),
            },
        child: Text(public ? 'Copy link' : 'Make public'),
      ),
    ]);
  }

  /// Makes [feed] public, copying its page's link, or private again.
  Future<void> _setVisibility(BuildContext context, Feed feed, FeedVisibility visibility) async {
    final feeds = Services.of(context).feeds;
    setState(() => _changingVisibility = true);
    try {
      final updated = await feeds.setVisibility(feed, visibility);
      if (!context.mounted) return;
      if (updated.pageUrl case final url? when visibility == FeedVisibility.public) {
        await Clipboard.setData(ClipboardData(text: url));
        if (context.mounted) tell(context, 'Public. Its page link is copied.');
      } else {
        tell(context, 'Private. Its page on listenjar.com is gone.');
      }
    } catch (e) {
      if (context.mounted) tell(context, failure('Couldn’t change who can see it', e, other: 'Try again.'));
    } finally {
      if (mounted) setState(() => _changingVisibility = false);
    }
  }

  Widget _toolbar(BuildContext context, Podcast show, List<PodcastEpisode> episodes) {
    final text = Theme.of(context).textTheme;
    Widget chip(EpisodeFilter filter, String label) {
      final on = _filter == filter;
      return TextButton(
        onPressed: () => setState(() => _filter = filter),
        style: TextButton.styleFrom(
          backgroundColor: on ? brand.accent : brand.inkTile,
          foregroundColor: on ? brand.white : brand.snow,
          minimumSize: const Size(0, 32),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          shape: StadiumBorder(side: BorderSide(color: on ? brand.accent : brand.inkLine)),
          textStyle: text.labelLarge!.copyWith(fontSize: 13),
        ),
        child: Text(label),
      );
    }

    // One line at any width: short of room, the chips scroll sideways, fading
    // out at the edge, rather than wrap onto a second line beside the sort
    // button. The padding lets the last scroll clear of the fade.
    const fade = 20.0;
    final chips = ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) => LinearGradient(
        colors: const [Color(0xFFFFFFFF), Color(0x00FFFFFF)],
        stops: [bounds.width > fade ? 1 - fade / bounds.width : 0, 1],
      ).createShader(bounds),
      child: ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.only(right: fade),
          child: Row(spacing: 8, children: [
            chip(EpisodeFilter.all, 'All'),
            chip(EpisodeFilter.unplayed, show.unplayed == 0 ? 'Unplayed' : 'Unplayed · ${show.unplayed}'),
            chip(EpisodeFilter.downloaded, 'Downloaded'),
          ]),
        ),
      ),
    );
    final oldestFirst = _firstFirst(show);
    final sort = Tooltip(
        message: switch ((show.serial, oldestFirst)) {
          (true, true) => 'First episode first',
          (true, false) => 'Last episode first',
          (false, true) => 'Oldest first',
          (false, false) => 'Newest first',
        },
        child: TextButton.icon(
          style: brand.button(brand.Tone.quietOnInk, brand.ButtonSize.sm).copyWith(
            backgroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: brand.inkTile, WidgetState.any: brand.inkTile.withAlpha(0)}),
          ),
          onPressed: () => setState(() => _oldestFirst = !oldestFirst),
          icon: GlyphIcon(oldestFirst ? Glyphs.arrowUp : Glyphs.arrowDown, size: 16),
          label: Text(show.serial ? (oldestFirst ? 'First' : 'Last') : (oldestFirst ? 'Oldest' : 'Newest')),
        ),
      );
    // The page's own width, not the window's: beside the sidebar, a mid-size
    // window leaves the chips too little room and they stack one per line.
    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < 680) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _searchField(context),
          const SizedBox(height: 12),
          Row(children: [Expanded(child: chips), const SizedBox(width: 8), sort]),
        ]);
      }
      return Row(children: [
        Expanded(child: chips),
        const SizedBox(width: 12),
        SizedBox(width: 240, child: _searchField(context)),
        const SizedBox(width: 4),
        sort,
      ]);
    });
  }

  /// Narrows the episodes to those whose title or show notes hold every word typed.
  Widget _searchField(BuildContext context) {
    final text = Theme.of(context).textTheme;
    void clear() => setState(_query.clear);
    return ListenableBuilder(
      listenable: _queryFocus,
      builder: (context, _) {
        final focused = _queryFocus.hasFocus;
        return AnimatedContainer(
          duration: brand.quick,
          curve: brand.easeOutExpo,
          height: 34,
          padding: const EdgeInsets.only(left: 12, right: 2),
          decoration: ShapeDecoration(
            color: brand.inkTile,
            shape: StadiumBorder(side: BorderSide(color: focused ? brand.accentLight.withValues(alpha: 0.7) : brand.inkLine, width: focused ? 1.5 : 1)),
          ),
          child: Row(children: [
            GlyphIcon(Glyphs.search, size: 18, color: focused ? brand.accentLight : brand.snowSoft),
            const SizedBox(width: 8),
            Expanded(
              child: Keys(
                focus: _queryFocus,
                bindings: [(on: const SingleActivator(LogicalKeyboardKey.escape), run: clear, typing: true)],
                child: TextField(
                  controller: _query,
                  focusNode: _queryFocus,
                  // A tap anywhere else puts the keyboard away; Flutter only
                  // does that for a mouse on a phone, not a finger.
                  onTapOutside: (_) => _queryFocus.unfocus(),
                  onChanged: (_) => setState(() {}),
                  style: text.bodyMedium!.copyWith(color: brand.snow, height: 1.2),
                  cursorColor: brand.accentLight,
                  decoration: InputDecoration(
                    isCollapsed: true,
                    border: InputBorder.none,
                    hintText: 'Search episodes',
                    hintStyle: text.bodyMedium!.copyWith(color: brand.snowSoft, height: 1.2),
                  ),
                ),
              ),
            ),
            if (_query.text.isNotEmpty)
              // Part of the field: clearing keeps the keyboard up.
              TextFieldTapRegion(child: IconButton(
                tooltip: 'Clear',
                visualDensity: VisualDensity.compact,
                iconSize: 16,
                onPressed: () {
                  clear();
                  _queryFocus.requestFocus();
                },
                icon: const GlyphIcon(Glyphs.close, color: brand.snowSoft),
              ))
            else
              const SizedBox(width: 10),
          ]),
        );
      },
    );
  }

  /// Makes a picture the listener picks the artwork of [feed], a podcast of
  /// their own: uploaded, on every device, and in its RSS while it's in
  /// their Cloud.
  Future<void> _uploadArtwork(BuildContext context, Feed feed) async {
    final feeds = Services.of(context).feeds;
    final file = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'Pictures', extensions: artworkExtensions, uniformTypeIdentifiers: ['public.image']),
    ]);
    if (file == null || !context.mounted) return;
    tell(context, 'Uploading the artwork…');
    try {
      await feeds.setArtwork(feed, await file.readAsBytes());
      if (context.mounted) tell(context, 'Artwork changed.');
    } catch (e) {
      if (!context.mounted) return;
      tell(context, switch (e) {
        UnreadablePicture() || PlanLimit() => '$e',
        _ => failure('Couldn’t change the artwork', e, other: 'Try another picture.'),
      });
    }
  }

  /// Makes a picture the listener picks the artwork of [show], a podcast of
  /// their own in the library.
  Future<void> _pickArtwork(BuildContext context, Podcast show) async {
    final podcasts = Services.of(context).podcasts;
    final file = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'Pictures', extensions: artworkExtensions, uniformTypeIdentifiers: ['public.image']),
    ]);
    if (file == null) return;
    try {
      await podcasts.setOwnArtwork(show, await file.readAsBytes());
    } catch (e) {
      if (context.mounted) tell(context, failure('Couldn’t change the artwork', e, other: 'Try another picture.'));
    }
  }
}

/// Unfollows [show], or removes a video, once the listener is sure, and
/// leaves its page. [feed], its Listenjar feed: a podcast of the listener's
/// own goes from every device, and a YouTube show in their Cloud leaves it.
Future<void> removeShow(BuildContext context, Podcast show, [Feed? feed]) async {
  final s = Services.of(context);
  if (show.isOwn && show.cloudFeedId != null && feed == null) {
    return tell(context, 'Sign in, in Settings, to delete “${show.title}” from all your devices.');
  }
  final downloaded = s.library.episodes(show.id, filter: EpisodeFilter.downloaded).length;
  final inCloud = feed?.inCloud ?? false;
  final sure = await confirm(
    context,
    title: show.isOwn ? 'Delete “${show.title}”?' : show.isYouTube ? 'Remove “${show.title}”?' : 'Unfollow “${show.title}”?',
    body: [
      if (show.isOwn)
        feed != null
          ? 'It and its videos leave your library on all your devices, with where you are in each.'
          : 'It and its videos leave your library, with where you are in each.'
      else if (show.isYouTube)
        'It leaves your library.'
      else if (show.kind == PodcastKind.youtubeFeed)
        'It leaves your library on all your devices.'
      else
        'Its new episodes stop arriving.',
      if (inCloud) show.isOwn ? 'Its audio and RSS feed link go too.' : 'It leaves your Cloud too, and its audio stops counting toward your storage.',
      if (downloaded > 0) downloaded == 1 ? 'Its download is deleted from this device.' : 'Its $downloaded downloads are deleted from this device.',
    ].join(' '),
    act: show.isOwn ? 'Delete' : show.isYouTube ? 'Remove' : 'Unfollow',
  );
  if (!sure || !context.mounted) return;
  final navigator = Navigator.of(context);
  try {
    if (feed != null && show.isOwn) {
      await s.feeds.remove(feed);
    } else if (feed != null && inCloud) {
      await s.feeds.takeOut(feed);
    }
  } catch (e) {
    if (context.mounted) tell(context, failure(show.isOwn ? 'Couldn’t delete it' : 'Couldn’t unfollow it', e, other: 'Try again.'));
    return;
  }
  await s.podcasts.unfollow(show);
  if (navigator.canPop()) navigator.pop();
}

/// When a YouTube playlist or channel on this device last changed, and when
/// YouTube was last asked about it.
final class _CheckedLine extends StatelessWidget {
  const _CheckedLine({required this.show});
  final Podcast show;

  @override
  Widget build(BuildContext context) => EveryMinute(builder: (context) {
    final line = syncStamps(changed: show.changedAt, checked: show.refreshedAt).join(' · ');
    return Text(
      '${line[0].toUpperCase()}${line.substring(1)}',
      style: Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.Surface.of(context).fgSoft),
    );
  });
}
