// Recognises the YouTube links Listenjar takes, as the website does
// (apps/web/src/lib/youtube.ts in the listenjar monorepo): a video, a playlist
// or a channel, rewritten to its canonical https form. A channel's may lead
// to one of its tabs.
import 'backend/api.dart' show SourceKind;

/// The tabs of a channel's page, in their order: what YouTube's own call in
/// links ([slug]) and the app calls them ([label]). YouTube keeps a channel's
/// videos, Shorts and live streams in playlists of their own too ([list],
/// before the rest of its UC id).
enum ChannelTab {
  videos('videos', 'Videos', 'UULF'),
  shorts('shorts', 'Shorts', 'UUSH'),
  live('streams', 'Live', 'UULV'),
  playlists('playlists', 'Playlists', null),
  releases('releases', 'Releases', null);

  const ChannelTab(this.slug, this.label, this.list);
  final String slug;
  final String label;
  final String? list;
}

final class YouTubeLink {
  const YouTubeLink(this.kind, this.id, this.url, {this.tab});
  final SourceKind kind;

  /// Video id, playlist id, channel id, or `@handle`.
  final String id;

  /// The canonical link. A channel by handle or name is canonical only once
  /// YouTube resolves it to `/channel/UC…`.
  final String url;

  /// The tab of a channel's page it leads to; null for the page itself.
  final ChannelTab? tab;
}

const _hosts = {'youtube.com', 'www.youtube.com', 'm.youtube.com', 'music.youtube.com', 'youtu.be'};
final _videoId = RegExp(r'^[\w-]{11}$');
final _listId = RegExp(r'^[\w-]{10,}$');

YouTubeLink? parseYouTubeLink(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;
  final url = Uri.tryParse(RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ? text : 'https://$text');
  if (url == null || !_hosts.contains(url.host.toLowerCase())) return null;

  final parts = url.pathSegments.where((p) => p.isNotEmpty).toList();
  final first = parts.elementAtOrNull(0) ?? '';
  final second = parts.elementAtOrNull(1) ?? '';
  final third = parts.elementAtOrNull(2) ?? '';

  if (url.host.toLowerCase() == 'youtu.be') return _videoId.hasMatch(first) ? _video(first) : null;
  if (first == 'playlist') {
    final list = url.queryParameters['list'] ?? '';
    return _listId.hasMatch(list)
      ? YouTubeLink(SourceKind.playlist, list, 'https://www.youtube.com/playlist?list=$list')
      : null;
  }
  if (first == 'watch') {
    final v = url.queryParameters['v'] ?? '';
    return _videoId.hasMatch(v) ? _video(v) : null;
  }
  if (const {'shorts', 'live', 'embed', 'v'}.contains(first)) return _videoId.hasMatch(second) ? _video(second) : null;
  if (first.startsWith('@') && first.length > 1) {
    // The @ as it is: some handles, YouTube knows no channel of after %40.
    return YouTubeLink(SourceKind.channel, first, 'https://www.youtube.com/@${Uri.encodeComponent(first.substring(1))}', tab: _tab(second));
  }
  if (const {'channel', 'c', 'user'}.contains(first) && second.isNotEmpty) {
    return YouTubeLink(SourceKind.channel, second, 'https://www.youtube.com/$first/${Uri.encodeComponent(second)}', tab: _tab(third));
  }
  return null;
}

/// The tab a channel's link ends in. Podcasts and courses are among the
/// playlists here.
ChannelTab? _tab(String slug) => switch (slug) {
  'podcasts' || 'courses' => ChannelTab.playlists,
  _ => ChannelTab.values.where((t) => t.slug == slug).firstOrNull,
};

/// The channel [id]'s link, to [tab] of its page if so.
YouTubeLink channelLink(String id, {ChannelTab? tab}) =>
  YouTubeLink(SourceKind.channel, id, 'https://www.youtube.com/channel/$id', tab: tab);

/// The playlist YouTube keeps of the channel [id]'s [tab].
YouTubeLink tabList(String id, ChannelTab tab) {
  final list = '${tab.list!}${id.substring(2)}';
  return YouTubeLink(SourceKind.playlist, list, 'https://www.youtube.com/playlist?list=$list');
}

/// The channel and its tab that the playlist [id] is one of YouTube's lists
/// of ([tabList]); null for any other.
(String, ChannelTab)? tabOfList(String id) {
  if (!_tabList.hasMatch(id)) return null;
  final tab = ChannelTab.values.firstWhere((t) => t.list == id.substring(0, 4));
  return ('UC${id.substring(4)}', tab);
}

/// Where [link] opens: a list that YouTube keeps of a channel's tab, on the
/// channel's page.
YouTubeLink pageOf(YouTubeLink link) => switch (link.kind == SourceKind.playlist ? tabOfList(link.id) : null) {
  (final channel, final tab) => channelLink(channel, tab: tab),
  null => link,
};

final _tabList = RegExp(r'^UU(LF|SH|LV)[\w-]{22}$');

YouTubeLink _video(String id) => YouTubeLink(SourceKind.video, id, 'https://www.youtube.com/watch?v=$id');

/// The canonical URL of the YouTube video [id], its source URL.
String youTubeVideoUrl(String id) => _video(id).url;

/// The one spelling of a source's URL: a show's (a playlist, a channel) or
/// an episode's (a video). Sources match by it everywhere: a show here and
/// the Listenjar feed made of it, an episode streaming from its source and
/// the same one uploaded, and the media bucket's key for its audio, a hash
/// of it (apps/backend/src/media.ts). Each source rewrites its own
/// variants statically, as YouTube's short, mobile and embed links become
/// its watch link; any other URL loses what never tells two apart.
String canonicalSourceUrl(String url) {
  if (parseYouTubeLink(url) case final youtube?) return youtube.url;
  final parsed = Uri.tryParse(url.trim());
  if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) return url.trim();
  final path = parsed.path.length > 1 && parsed.path.endsWith('/') ? parsed.path.substring(0, parsed.path.length - 1) : parsed.path;
  return parsed.replace(
    scheme: parsed.scheme == 'http' ? 'https' : parsed.scheme.toLowerCase(),
    host: parsed.host.toLowerCase(),
    path: path,
    fragment: null,
  ).removeFragment().toString();
}

String kindLabel(SourceKind kind) => switch (kind) {
  SourceKind.video => 'YouTube video',
  SourceKind.playlist => 'YouTube playlist',
  SourceKind.channel => 'YouTube channel',
};

/// An Apple Podcasts link: a show, and the episode when it names one
/// (`podcasts.apple.com/us/podcast/name/id1200361736?i=1000803767035`).
final class ApplePodcastsLink {
  const ApplePodcastsLink(this.showId, this.episodeId);

  /// Apple's id for the show, its `collectionId`.
  final String showId;

  /// Apple's id for the episode, its `trackId`.
  final String? episodeId;
}

const _appleHosts = {'podcasts.apple.com', 'itunes.apple.com'};

ApplePodcastsLink? parseApplePodcastsLink(String input) {
  final text = input.trim();
  final url = Uri.tryParse(RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ? text : 'https://$text');
  if (url == null || !_appleHosts.contains(url.host.toLowerCase())) return null;
  final show = url.pathSegments.map(RegExp(r'^id(\d+)$').firstMatch).nonNulls.lastOrNull?.group(1);
  if (show == null) return null;
  final episode = url.queryParameters['i'];
  return ApplePodcastsLink(show, episode != null && RegExp(r'^\d+$').hasMatch(episode) ? episode : null);
}
