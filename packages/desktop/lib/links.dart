// Recognises the YouTube links Listenjar takes, as the website does
// (apps/web/src/lib/youtube.ts in the listenjar monorepo): a video, a playlist
// or a channel, rewritten to its canonical https form. A channel's may lead
// to one of its tabs.
//
// And the app's own addresses, at app.listenjar.com, where it runs in a
// browser: what a link shared from the app is, so it opens for anyone with
// nothing installed, and what that browser's address bar says. The installed
// apps open the same paths at their own scheme, listenjar://podcasts/… (the
// first segment where a link's host would be). They are listenjar.com's
// (apps/web's podcast pages) wherever listenjar.com has the page, so one path
// names one show on both:
//
//   /podcasts/youtube/channel/UC…          a YouTube channel (…/shorts: a tab of it)
//   /podcasts/youtube/playlist/PL…         a YouTube playlist
//   /podcasts/youtube/video/dQw4w9WgXcQ    a YouTube video
//   /podcasts/<title slug>-<feed id>       a podcast Listenjar hosts, of a listener's own
//   /podcasts/feed/feeds.megaphone.fm/abc  any other podcast, by its feed: https://feeds.megaphone.fm/abc
//   /podcasts/feed/http:/example.com/rss   a feed that isn't https
//
// `?episode=<guid>` is one of a podcast's episodes, by its guid in the feed;
// a YouTube video is its own address. The sections are /, /library,
// /search, /up-next, /downloads and /settings (shell.dart).
import 'package:flutter/foundation.dart' show kIsWeb;

import 'backend/api.dart' show SourceKind;
import 'config.dart' show appScheme, currentConfig;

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

/// Where the app runs in a browser.
const appHost = 'app.listenjar.com';

/// YouTube's: youtube.com and every name under it (www., m., music.), as
/// Android sends this app taps on them (AndroidManifest.xml), and youtu.be.
bool _youTubeHost(String host) => host == 'youtube.com' || host.endsWith('.youtube.com') || host == 'youtu.be';
final _videoId = RegExp(r'^[\w-]{11}$');
final _listId = RegExp(r'^[\w-]{10,}$');

YouTubeLink? parseYouTubeLink(String input) {
  final text = input.trim();
  if (text.isEmpty) return null;
  final url = Uri.tryParse(RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ? text : 'https://$text');
  if (url == null || !_youTubeHost(url.host.toLowerCase())) return null;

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

// The app's own addresses.

/// The feed of the podcast Listenjar hosts as [id], a listener's own, which
/// anyone with its address may follow: at rss.listenjar.com (config.dart).
Uri hostedFeed(String id) {
  final rss = currentConfig().rss;
  return rss.replace(path: '${rss.path.replaceFirst(RegExp(r'/$'), '')}/$id.xml');
}

/// The hosted feed's id in [feedUrl], if it's one.
String? hostedFeedId(String feedUrl) {
  final prefix = hostedFeed('').toString().replaceFirst(RegExp(r'\.xml$'), '');
  if (!feedUrl.startsWith(prefix)) return null;
  return RegExp(r'^([0-9a-z]{12})\.xml$').firstMatch(feedUrl.substring(prefix.length))?.group(1);
}

/// The sections' addresses (shell.dart's Section).
const appSections = {'/', '/library', '/search', '/up-next', '/downloads', '/settings'};

/// Settings' own pages, at `/settings/<name>` (settings_page.dart's
/// SettingsPane).
const settingsPages = {'account', 'playback', 'downloads', 'appearance', 'shows', 'updates', 'privacy'};

/// What one of the app's addresses names.
sealed class AppAddress {
  const AppAddress();
}

/// A section, by its path (`/library`), or a page of Settings
/// (`/settings/account`).
final class SectionAddress extends AppAddress {
  const SectionAddress(this.path);
  final String path;
}

/// A YouTube video, playlist or channel, on a tab of the channel's page if
/// the link says, and an optional start timestamp (`?t=<seconds>`). A shared
/// video's says more: the playlist or channel it was shared from
/// (`?list=`), and a quote, by the starts of its first and last words
/// (`?t=2549.76-2575.2`) in its caption track (`?cc=a.en`), which
/// listenjar.com reads the words from.
final class YouTubeAddress extends AppAddress {
  const YouTubeAddress(this.link, {this.startAt, this.quote, this.track, this.list});
  final YouTubeLink link;
  final Duration? startAt;
  final QuoteSpan? quote;

  /// The caption track [quote] is in, by YouTube's name for it (`a.en`).
  final String? track;

  /// The playlist (PL…) or channel (UC…) the video was shared from.
  final String? list;
}

/// Where a quote is said: the starts of its first and last words.
typedef QuoteSpan = ({Duration from, Duration to});

/// A podcast by its [feed], at its [episode] if one, by guid, and an optional
/// start timestamp (`?t=<seconds>`); a feed Listenjar hosts says its id too.
final class PodcastAddress extends AppAddress {
  const PodcastAddress(this.feed, {this.hostedId, this.episode, this.startAt});
  final Uri feed;

  /// The Listenjar feed it is, for a listener's own podcast.
  final String? hostedId;
  final String? episode;
  final Duration? startAt;
}

/// Where the app is in a browser: the page's own origin when it is the one
/// there (a build against local servers says its own, not production's),
/// app.listenjar.com from the installed apps.
String get _appOrigin => kIsWeb ? Uri.base.origin : 'https://$appHost';

/// The link to [path], an address in the web app.
String appUrl(String path) => '$_appOrigin$path';

/// The public viral link to [path] on listenjar.com: what Share and Copy link
/// produce, so social platforms render rich Satori cards, search engines index
/// it, and installed apps open it via Universal/App Links.
String shareUrl(String path) => '${currentConfig().web.origin}$path';

/// Builds the Satori card PNG URL on listenjar.com for [address] (`format`:
/// `'og'`, `'square'`, or `'story'`).
Uri? cardImageUrl(String address, {String format = 'story'}) {
  final uri = Uri.tryParse(address);
  if (uri == null) return null;
  final parsed = parseAppAddress(uri);
  final web = currentConfig().web;
  final base = web.origin;
  switch (parsed) {
    case YouTubeAddress(:final link, :final startAt, :final quote, :final track, :final list):
      final params = <String, String>{
        if (format != 'og') 'format': format,
        ..._moment(startAt, quote: quote, track: track, list: quote == null ? null : list),
      };
      final path = youtubeAddress(link);
      return Uri.parse('$base$path/card.png').replace(queryParameters: params.isEmpty ? null : params);
    case PodcastAddress(hostedId: _?, :final episode, :final startAt):
      final params = <String, String>{
        if (episode != null && episode.isNotEmpty) 'episode': episode,
        if (startAt != null && startAt.inSeconds > 0) 't': '${startAt.inSeconds}',
        if (format != 'og') 'format': format,
      };
      return Uri.parse('$base${uri.path}/card.png').replace(queryParameters: params.isEmpty ? null : params);
    case PodcastAddress(:final feed, :final episode, :final startAt):
      final params = <String, String>{
        'feed': feed.toString(),
        if (episode != null && episode.isNotEmpty) 'episode': episode,
        if (startAt != null && startAt.inSeconds > 0) 't': '${startAt.inSeconds}',
        if (format != 'og') 'format': format,
      };
      return Uri.parse('$base/podcasts/feed-card.png').replace(queryParameters: params);
    case SectionAddress() || null:
      return null;
  }
}

/// [path] with `?episode=`[episode] and the moment ([_moment]), if any.
String _at(String path, {String? episode, Duration? startAt, QuoteSpan? quote, String? track, String? list}) {
  final params = <String, String>{
    if (episode != null && episode.isNotEmpty) 'episode': episode,
    ..._moment(startAt, quote: quote, track: track, list: list),
  };
  return params.isEmpty ? path : '$path?${Uri(queryParameters: params).query}';
}

/// A moment's query: the list it was shared from, `t` (a second, or a
/// quote's two, to the hundredth) and the quote's caption track.
Map<String, String> _moment(Duration? startAt, {QuoteSpan? quote, String? track, String? list}) => {
  if (list != null && list.isNotEmpty) 'list': list,
  if (quote != null)
    't': '${_seconds(quote.from)}-${_seconds(quote.to)}'
  else if (startAt != null && startAt.inSeconds > 0)
    't': '${startAt.inSeconds}',
  if (quote != null && track != null && track.isNotEmpty) 'cc': track,
};

/// [d] in seconds, to the hundredth, as short as it says it: 2549.76, 2575.2.
String _seconds(Duration d) {
  final hundredths = (d.inMilliseconds / 10).round();
  final whole = hundredths ~/ 100;
  final rest = hundredths % 100;
  if (rest == 0) return '$whole';
  return '$whole.${rest.toString().padLeft(2, '0')}'.replaceFirst(RegExp(r'0$'), '');
}

/// The address of the YouTube video, playlist or channel [link], on its tab
/// if it leads to one, and optional [startAt] timestamp; a video's, shared,
/// with the [list] it came from and a [quote] in caption [track].
String youtubeAddress(YouTubeLink link, {Duration? startAt, QuoteSpan? quote, String? track, String? list}) => _at(
  [
    '/podcasts/youtube/${link.kind.name}/${Uri.encodeComponent(link.id)}',
    if (link.tab case final tab?) '/${tab.slug}',
  ].join(),
  startAt: quote?.from ?? startAt,
  quote: quote,
  track: track,
  list: list,
);

/// The address of the podcast whose feed is at [feedUrl], at its [episode]
/// and [startAt] if given: the feed's own address after `https://`.
String feedAddress(String feedUrl, {String? episode, Duration? startAt}) {
  final feed = feedUrl.trim();
  final secure = !feed.toLowerCase().startsWith('http://');
  final rest = feed.replaceFirst(RegExp(r'^https?://', caseSensitive: false), '');
  return _at(
    Uri(pathSegments: ['podcasts', 'feed', if (!secure) 'http:', ...rest.split('/')]).toString().replaceFirst(RegExp('^(?!/)'), '/'),
    episode: episode,
    startAt: startAt,
  );
}

/// The address of the podcast Listenjar hosts as feed [id], called [title],
/// at its [episode] and [startAt] if given: listenjar.com's for its page.
String hostedAddress(String id, String title, {String? episode, Duration? startAt}) {
  final slug = slugify(title);
  return _at('/podcasts/${slug.isEmpty ? id : '$slug-$id'}', episode: episode, startAt: startAt);
}

/// `t` as a link writes it: a second (`2549`), or a quote's first and last
/// words' (`2549.76-2575.2`).
({Duration? at, QuoteSpan? quote}) _parseMoment(String? raw) {
  final m = raw == null ? null : RegExp(r'^(\d+(?:\.\d{1,3})?)(?:-(\d+(?:\.\d{1,3})?))?$').firstMatch(raw);
  if (m == null) return (at: null, quote: null);
  Duration? read(String? s) => s == null ? null : Duration(milliseconds: (double.parse(s) * 1000).round());
  final from = read(m.group(1))!;
  final to = read(m.group(2));
  final at = from.inSeconds > 0 ? Duration(seconds: from.inSeconds) : null;
  if (to == null || to < from || to - from > const Duration(minutes: 3)) return (at: at, quote: null);
  return (at: at, quote: (from: from, to: to));
}

/// What the app's address [url] names, its path and query read: null for
/// one that names nothing here.
AppAddress? parseAppAddress(Uri url) {
  final parts = url.pathSegments.where((p) => p.isNotEmpty).toList();
  final episode = switch (url.queryParameters['episode']) {
    final guid? when guid.isNotEmpty => guid,
    _ => null,
  };
  final (:at, :quote) = _parseMoment(url.queryParameters['t']);
  final startAt = at;
  if (parts.isEmpty) return const SectionAddress('/');
  if (parts.first != 'podcasts') {
    return switch (parts) {
      [final section] when appSections.contains('/$section') => SectionAddress('/$section'),
      ['settings', final page] when settingsPages.contains(page) => SectionAddress('/settings/$page'),
      ['settings', 'account', 'sign-in-methods'] => const SectionAddress('/settings/account/sign-in-methods'),
      // The email form, a step of signing in: opened afresh, it starts there.
      ['settings', 'account', 'email' || 'password'] => const SectionAddress('/settings/account'),
      _ => null,
    };
  }
  return switch (parts.skip(1).toList()) {
    ['youtube', final kind, final id, ...final tab] when tab.length <= 1 => switch (parseYouTubeLink(switch (kind) {
      'video' => 'https://www.youtube.com/watch?v=$id',
      'playlist' => 'https://www.youtube.com/playlist?list=$id',
      'channel' when id.startsWith('@') => 'https://www.youtube.com/$id/${tab.firstOrNull ?? ''}',
      'channel' => 'https://www.youtube.com/channel/$id/${tab.firstOrNull ?? ''}',
      _ => '',
    })) {
      final link? => YouTubeAddress(
        link,
        startAt: startAt,
        quote: quote,
        track: url.queryParameters['cc'],
        list: switch (url.queryParameters['list']) {
          final list? when RegExp(r'^[\w-]{10,200}$').hasMatch(list) => list,
          _ => null,
        },
      ),
      null => null,
    },
    ['feed', final first, ...final rest] => switch (Uri.tryParse(
      first == 'http:' ? 'http://${rest.join('/')}' : 'https://${[first, ...rest].join('/')}',
    )) {
      final feed? when feed.host.isNotEmpty => PodcastAddress(feed, episode: episode, startAt: startAt),
      _ => null,
    },
    [final segment] => switch (_hostedId.firstMatch(segment)?.group(1)) {
      final id? => PodcastAddress(hostedFeed(id), hostedId: id, episode: episode, startAt: startAt),
      null => null,
    },
    _ => null,
  };
}

/// A hosted feed's id at the end of its page's segment, `<slug>-<id>` or
/// `<id>`: 12 of Crockford's base32 (apps/web's podcastUrl.ts).
final _hostedId = RegExp(r'^(?:[a-z0-9-]*-)?([0-9abcdefghjkmnpqrstvwxyz]{12})$');

/// The app's address in [input]: a link to listenjar.com/podcasts/…,
/// app.listenjar.com (in a browser, the page's own origin too), or the same
/// path at the installed apps' scheme, `listenjar://podcasts/youtube/video/…`.
AppAddress? parseAppLink(String input) {
  final text = input.trim();
  if (Uri.tryParse(text) case final link? when link.scheme == appScheme) {
    return parseAppAddress(Uri(
      pathSegments: [if (link.host.isNotEmpty) link.host, ...link.pathSegments],
      queryParameters: link.hasQuery ? link.queryParameters : null,
    ));
  }
  final url = Uri.tryParse(RegExp(r'^https?://', caseSensitive: false).hasMatch(text) ? text : 'https://$text');
  if (url == null || url.host.isEmpty) return null;
  final host = url.host.toLowerCase();
  final isWebOrigin = host == 'listenjar.com' || host == 'www.listenjar.com' || url.origin == currentConfig().web.origin;
  if (isWebOrigin) {
    final parsed = parseAppAddress(url);
    return parsed is SectionAddress ? null : parsed;
  }
  if (host != appHost && url.origin != _appOrigin) return null;
  return parseAppAddress(url);
}

// Russian titles read as Latin in an address, not as percent escapes; so do
// Latin letters with marks.
const _latin = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e', 'ж': 'zh', 'з': 'z', 'и': 'i', 'й': 'y',
  'к': 'k', 'л': 'l', 'м': 'm', 'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u', 'ф': 'f',
  'х': 'kh', 'ц': 'ts', 'ч': 'ch', 'ш': 'sh', 'щ': 'shch', 'ъ': '', 'ы': 'y', 'ь': '', 'э': 'e', 'ю': 'yu', 'я': 'ya',
  'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', 'æ': 'ae', 'ç': 'c', 'è': 'e', 'é': 'e', 'ê': 'e',
  'ë': 'e', 'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i', 'ñ': 'n', 'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o',
  'ø': 'o', 'œ': 'oe', 'ß': 'ss', 'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u', 'ý': 'y', 'ÿ': 'y',
};

/// A title's slug, as listenjar.com makes it (apps/web's podcastUrl.ts):
/// lowercase ASCII words joined by hyphens, up to 60 characters, maybe
/// empty. Only people read it: the id after it finds the show.
String slugify(String title) {
  final words = title
    .toLowerCase()
    .split('')
    .map((char) => _latin[char] ?? char)
    .join()
    .split(RegExp('[^a-z0-9]+'))
    .where((word) => word.isNotEmpty)
    .toList();
  var slug = '';
  for (final word in words) {
    final next = slug.isEmpty ? word : '$slug-$word';
    if (next.length > 60) break;
    slug = next;
  }
  return slug.isNotEmpty ? slug : (words.firstOrNull ?? '').substring(0, (words.firstOrNull ?? '').length.clamp(0, 60));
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
