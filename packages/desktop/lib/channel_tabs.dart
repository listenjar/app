// The tabs of a YouTube channel's page (show_page.dart): its videos, and as
// it has them its Shorts, its live streams, its playlists, podcasts first,
// and its releases. Which it has, YouTube says when the page opens
// ([ChannelTabs]), and the library keeps for the next time. Shorts and live
// streams list as a playlist's videos do, those YouTube keeps of them
// (youtube_listing.dart); playlists and releases ([PlaylistListing]) open
// pages of their own.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:material_ui/material_ui.dart';

import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'podcasts.dart';
import 'theme.dart' as brand;
import 'youtube.dart';
import 'youtube_listing.dart';

final _log = Logger('channel');

/// How long YouTube may take over a page.
const _pageTimeout = Duration(seconds: 30);

/// The page of the channel [podcast], a show in the library: what YouTube
/// says of it, and what its tabs but the first list.
final class ChannelTabs extends ChangeNotifier {
  ChannelTabs(this._library, this._podcasts, this._youtube, this.podcast, {this._page}) {
    if (_page == null) unawaited(_ask().then((_) {}, onError: (Object _) {}));
  }

  final Library _library;
  final Podcasts _podcasts;
  final YouTubeService _youtube;
  final int podcast;
  final _life = CancellationToken();

  /// What YouTube last said: its playlists list from it.
  ChannelPage? _page;
  Future<ChannelPage>? _asking;

  /// Why it didn't say.
  Object? error;

  final _videos = <ChannelTab, YouTubeListing>{};
  final _playlists = <ChannelTab, PlaylistListing>{};

  /// The tabs there are, in order; null until YouTube has said once. One in
  /// the library has its videos there, whatever YouTube has.
  List<ChannelTab>? get tabs {
    final show = _library.podcast(podcast);
    final has = show?.tabs;
    if (show == null || has == null) return null;
    return [for (final t in ChannelTab.values) if (has.contains(t) || t == ChannelTab.videos && _kept(show)) t];
  }

  static bool _kept(Podcast show) => show.followed || show.kind != PodcastKind.youtubeFeed;

  Future<ChannelPage> _ask() => _asking ??= _askNow().whenComplete(() => _asking = null);

  Future<ChannelPage> _askNow() async {
    // Not while the page that asks is being built.
    await Future<void>.delayed(Duration.zero);
    try {
      final show = _library.podcast(podcast) ?? (throw CancelledException());
      error = null;
      return _page = await _podcasts.channelPage(show, _life.merge(TimeoutCancellationToken(_pageTimeout)));
    } catch (e, stack) {
      if (!_life.isCancelled) {
        _log.warning('Asking for channel $podcast failed', e, stack);
        error = e;
      }
      rethrow;
    } finally {
      if (!_life.isCancelled) notifyListeners();
    }
  }

  /// [tab]'s videos, a playlist YouTube keeps; null until it's [open]ed.
  YouTubeListing? videos(ChannelTab tab) => _videos[tab];
  PlaylistListing? playlists(ChannelTab tab) => _playlists[tab];

  /// Starts listing [tab]. The videos' is the show's own.
  void open(ChannelTab tab) {
    if (tab == ChannelTab.videos || _videos.containsKey(tab) || _playlists.containsKey(tab)) return;
    if (tab.list == null) {
      _playlists[tab] = PlaylistListing(_youtube, tab, (fresh) async => fresh ? _ask() : _page ?? _ask())..addListener(notifyListeners);
    } else {
      final show = _podcasts.openTab(_library.podcast(podcast)!, tab);
      _videos[tab] = YouTubeListing(_library, _youtube, show.id, show.source!)..addListener(notifyListeners);
    }
  }

  @override
  void dispose() {
    _life.cancel();
    for (final l in _videos.values) {
      l.dispose();
    }
    for (final l in _playlists.values) {
      l.dispose();
    }
    super.dispose();
  }
}

/// A channel's playlists or releases, a page at a time as the listener
/// scrolls.
final class PlaylistListing extends ChangeNotifier {
  PlaylistListing(this._youtube, this.tab, this._channel) {
    unawaited(more());
  }

  final YouTubeService _youtube;
  final ChannelTab tab;

  /// The channel's page; asked for again if fresh, as the one there is may be
  /// of a YouTube session that has ended.
  final Future<ChannelPage> Function(bool fresh) _channel;
  final _life = CancellationToken();

  List<SearchResult> playlists = const [];
  bool ended = false;

  /// Why the last page didn't come, until one does.
  Object? error;
  PlaylistsPage? _page;
  Future<void>? _loading;

  Future<void> more() {
    if (ended || error != null) return Future.value();
    return _loading ??= _more(fresh: false).whenComplete(_loaded);
  }

  /// Reads its way back from the start.
  Future<void> retry() {
    error = null;
    _page = null;
    return _loading ??= _more(fresh: true).whenComplete(_loaded);
  }

  void _loaded() {
    _loading = null;
    if (!_life.isCancelled) notifyListeners();
  }

  Future<void> _more({required bool fresh}) async {
    // Not while the widget that asked is being built or laid out.
    await Future<void>.delayed(Duration.zero);
    if (_life.isCancelled) return;
    notifyListeners();
    try {
      final token = _life.merge(TimeoutCancellationToken(_pageTimeout));
      final channel = await _channel(fresh).asCancellable(token);
      final session = await _youtube.session(token);
      final had = _page == null ? const <SearchResult>[] : playlists;
      final seen = {for (final p in had) p.id};
      final found = <SearchResult>[];
      // Of a YouTube.js that's replaced, it's read from the start again, on
      // to what isn't listed yet.
      var page = switch (_page) {
        final last? when session.playlistsGoOn(last) => last,
        _ => null,
      };
      final again = page == null;
      do {
        page = page == null ? await session.firstPlaylists(channel, tab, token) : await session.nextPlaylists(page, token);
        found.addAll([for (final p in page.playlists) if (seen.add(p.id)) p]);
      } while (again && found.isEmpty && page.more);
      _life.throwIfCancelled();
      _page = page;
      ended = !page.more;
      playlists = [...had, ...found];
    } on CancelledException {
      if (!_life.isCancelled) error = 'YouTube took too long to answer';
    } catch (e, stack) {
      if (_life.isCancelled) return;
      _log.warning('Listing a channel’s ${tab.slug} failed', e, stack);
      error = e;
    }
  }

  @override
  void dispose() {
    _life.cancel();
    super.dispose();
  }
}

/// The tabs, on ink. Scrolls sideways where they don't fit. While [tabs]
/// isn't known, the shape of what's coming.
final class ChannelTabBar extends StatelessWidget {
  const ChannelTabBar({super.key, required this.tabs, required this.chosen, required this.onChanged});
  final List<ChannelTab>? tabs;
  final ChannelTab chosen;
  final ValueChanged<ChannelTab> onChanged;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    // Focus rings reach past it.
    clipBehavior: Clip.none,
    child: DecoratedBox(
      decoration: BoxDecoration(color: brand.inkTile, borderRadius: BorderRadius.circular(999)),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Row(children: [
          for (final tab in tabs ?? [chosen]) _segment(context, tab),
          if (tabs == null)
            for (final width in const [64.0, 48.0, 84.0])
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Container(width: width - 32, height: 10, decoration: BoxDecoration(color: brand.inkLine, borderRadius: BorderRadius.circular(5))),
              ),
        ]),
      ),
    ),
  );

  Widget _segment(BuildContext context, ChannelTab tab) {
    final on = tab == chosen;
    return Semantics(
      selected: on,
      child: TextButton(
        onPressed: () => onChanged(tab),
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16, vertical: 12)),
          animationDuration: brand.quick,
          backgroundColor: WidgetStatePropertyAll(on ? const Color(0x1FFFFFFF) : const Color(0x00FFFFFF)),
          overlayColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
          foregroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: brand.snow, WidgetState.any: on ? brand.snow : brand.snowSoft}),
          textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14)),
          shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff)),
        ),
        child: Text(tab.label),
      ),
    );
  }
}
