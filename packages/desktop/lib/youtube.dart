// What Listenjar asks of YouTube, through youtubei (YouTube.js in QuickJS):
// search, what a video, playlist or channel holds, and a downloadable audio
// stream for a video. [YouTubeService] keeps one runtime for the app's whole
// life; the link field's search, adding and the sync engine all share it.
// The sync side is ported from the Listenbox client's Go sync engine
// (crates/sync-engine/innertube.go): the same playability rules, the same
// client fallbacks, the same request budget, but audio only, since a
// Listenjar feed is a podcast.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:youtubei/misc.dart' as Misc; // ignore: library_prefixes
import 'package:youtubei/youtubei.dart';
import 'package:youtubei/yt.dart' as YT; // ignore: library_prefixes
import 'package:youtubei/yt_nodes.dart' as YTNodes; // ignore: library_prefixes

import 'chapters.dart';
import 'config.dart' show currentConfig;
import 'human_check.dart';
import 'links.dart' show ChannelTab, tabOfList;
import 'log.dart';
import 'net.dart' show closeIdle, silence, unreachable;
import 'transfer.dart' show TransferStatusException;
import 'youtube_account.dart';
import 'youtubejs_updates.dart';

final _log = Logger('youtube');
final _httpLog = Logger('youtube.http');
final _jsLog = Logger('youtube.js');

void _logJs(String level, String message) => _jsLog.log(switch (level) {
  'error' => Level.SEVERE,
  'warning' => Level.WARNING,
  'info' => Level.INFO,
  _ => Level.FINE,
}, message);

/// A video that can't play yet: a live stream going on, or one, or a
/// premiere, still to come.
enum LiveState { live, upcoming }

/// A video in a source, as the playlist listed it.
final class Video {
  const Video({required this.id, required this.title, this.durationSeconds, this.channelId, this.channel, this.live, this.published});
  final String id;

  /// Null where the listing gives none: a video that's private, deleted or
  /// not out yet.
  final String? title;
  final int? durationSeconds;

  /// Who made it, where the listing says.
  final String? channelId;
  final String? channel;

  /// Null for one that plays.
  final LiveState? live;

  /// When it came out, as near as the listing says.
  final RoughDate? published;
}

/// A moment give or take [within]: what a listing's `4d ago` comes to.
typedef RoughDate = ({DateTime at, Duration within});

/// What `4d ago`, `Streamed 2mo ago` or `1 hour ago` says: in the middle of
/// the unit YouTube rounded down to, give or take half of it. Null for what
/// says no time ago.
RoughDate? listedAge(String text) {
  final m = _ago.firstMatch(text.trim());
  if (m == null) return null;
  final unit = switch (m[2]!) {
    's' || 'sec' || 'second' => const Duration(seconds: 1),
    'm' || 'min' || 'minute' => const Duration(minutes: 1),
    'h' || 'hr' || 'hour' => const Duration(hours: 1),
    'd' || 'day' => const Duration(days: 1),
    'w' || 'wk' || 'week' => const Duration(days: 7),
    'mo' || 'month' => _month,
    _ => _year,
  };
  final at = DateTime.now().toUtc().subtract(unit * (int.parse(m[1]!) + 0.5));
  return (at: at, within: unit ~/ 2);
}

/// Whether [date] is near enough to show the day it says, not how long ago: to
/// the hour. What comes before or after it still has to mind how rough it is.
bool saysTheDay(RoughDate date) => date.within <= const Duration(minutes: 30);

final _ago = RegExp(r'(?:^|\s)(\d+)\s*(mo|month|wk|week|w|sec|second|s|min|minute|m|hr|hour|h|day|d|yr|year|y)s?\s+ago$');
const _month = Duration(hours: 730);
const _year = Duration(hours: 8766);

/// Everything a source holds right now.
final class Snapshot {
  const Snapshot({required this.title, required this.artworkUrl, this.owner, required this.videos, required this.canRemove});
  final String title;
  final String? artworkUrl;

  /// Whose playlist it is; null for an album, which is nobody's.
  final ({String id, String name})? owner;

  /// What's still live among them.
  final List<Video> videos;

  /// Whether a video missing from [videos] is gone from the source. False
  /// when YouTube warned that it hid some (unavailable videos), and for a
  /// single video, which stays once it is in the feed.
  final bool canRemove;
}

/// A page of a playlist or of a channel's tab, to look at: as many videos
/// as YouTube gave, in its order.
final class ListingPage {
  const ListingPage._({this.title, this.description, this.artworkUrl, this.owner, required this.videos, required this._next, this._yt});

  /// The playlist's own, on its first page. A channel's tabs are playlists
  /// named for that: what the channel is, [YouTube.channel] says.
  final String? title;
  final String? description;
  final String? artworkUrl;

  /// Whose playlist it is; null for an album, which is nobody's.
  final ({String id, String name})? owner;
  final List<Video> videos;
  final Future<ListingPage> Function(CancellationToken token)? _next;
  final Innertube? _yt;

  /// Whether [YouTube.nextPage] has more.
  bool get more => _next != null;
}

/// What a channel's page says: the channel, and which tabs it has.
final class ChannelPage {
  const ChannelPage._({
    required this.id,
    required this.title,
    required this.description,
    required this.artworkUrl,
    required this.tabs,
    required this._channel,
    required this._yt,
  });
  final String id;
  final String title;
  final String description;
  final String? artworkUrl;
  final Set<ChannelTab> tabs;
  final YT.Channel _channel;
  final Innertube _yt;
}

/// A page of a channel's playlists or releases.
final class PlaylistsPage {
  const PlaylistsPage._(this.playlists, this._next, this._yt);
  final List<SearchResult> playlists;
  final YT.Feed? _next;
  final Innertube? _yt;

  /// Whether [YouTube.nextPlaylists] has more.
  bool get more => _next != null;
}

/// What a video's page says of it, whether it plays or not.
final class VideoPage {
  const VideoPage._({
    required this.id,
    required this.title,
    required this.channel,
    required this.channelId,
    required this.description,
    required this.publishedAt,
    required this.durationSeconds,
    required this.artworkUrl,
    required this.live,
    required this.startsAt,
    required this.unavailable,
  });
  final String id;

  /// Null when YouTube tells nothing of it but why it's [unavailable].
  final String? title;
  final String? channel;
  final String? channelId;
  final String description;

  /// Null for one still to come.
  final DateTime? publishedAt;
  final int? durationSeconds;
  final String? artworkUrl;
  final LiveState? live;

  /// When a stream still to come is to start.
  final DateTime? startsAt;

  /// Why it doesn't play, in YouTube's words: private, for members only, for
  /// the signed in. Not for one that is [live].
  final String? unavailable;
}

/// What the listener added, resolved: its canonical URL and how it looks.
final class Resolved {
  const Resolved({required this.url, required this.title, required this.artworkUrl, this.description, this.publishedAt});
  final String url;
  final String title;
  final String? artworkUrl;

  /// A video's description and publication, or a channel's description;
  /// null for a playlist.
  final String? description;
  final DateTime? publishedAt;
}

/// Something search found that the listener can add: a video, a playlist or
/// a channel, with its canonical link and what to show for it.
final class SearchResult {
  const SearchResult({
    required this.kind,
    required this.id,
    required this.url,
    required this.title,
    required this.details,
    required this.thumbnailUrl,
    this.badge,
    this.published,
    this.description,
    this.publishedAt,
    this.channelId,
    this.live,
    this.podcast = false,
  });
  final SourceRefKind kind;
  final String id;
  final String url;
  final String title;

  /// Who made it and how many watched: `Cercle · 69M views`.
  final List<String> details;
  final String? thumbnailUrl;

  /// What sits on the thumbnail: a video's length (`2:13:48`) or a
  /// playlist's size (`24 videos`).
  final String? badge;

  /// When a video came out, as near as YouTube's list says: `2 weeks ago`.
  final RoughDate? published;

  /// A video's length, as [badge] says it: `2:13:48`, `4:05`.
  Duration? get length {
    if (kind != SourceRefKind.video || badge == null || !RegExp(r'^\d+(:\d{2}){1,2}$').hasMatch(badge!)) return null;
    return Duration(seconds: badge!.split(':').fold(0, (total, part) => total * 60 + int.parse(part)));
  }

  /// A pasted video's description and publication, which its lookup reads;
  /// null for what search lists.
  final String? description;
  final DateTime? publishedAt;

  /// The channel a video is of.
  final String? channelId;

  /// A video that can't play yet.
  final LiveState? live;

  /// A playlist its channel calls a podcast.
  final bool podcast;

  /// Who made it: of [details], the first. Views come after.
  String? get channel => switch (details.firstOrNull) {
    final name? when kind == SourceRefKind.video && !_views.hasMatch(name) => name,
    _ => null,
  };
}

/// A stream YouTube's media servers have, with what to send them.
sealed class RemoteStream {
  const RemoteStream({required this.url, required this.userAgent, required this.identity, required this.format});
  final Uri url;
  final String userAgent;

  /// Which rendition this is; a saved partial download resumes only into the
  /// same one.
  final String identity;
  final Misc.Format format;

  /// A live stream that has ended, which YouTube hasn't processed yet: its
  /// media servers send it as numbered segments, about 5 s each, with no
  /// length to ask ranges of (StreamServer plays them as a timeline).
  bool get segmented => url.queryParameters['source'] == 'yt_live_broadcast';
}

/// A video's sound: the only thing of YouTube's that ever leaves the device,
/// on an RSS plan (sync.dart).
final class MediaStream extends RemoteStream {
  const MediaStream({required super.url, required super.userAgent, required super.identity, required super.format});
}

/// A video's picture, without its sound. It's watched and kept on this
/// device; nothing uploads it (uploads.dart refuses a file with a picture).
final class PictureStream extends RemoteStream {
  const PictureStream({required super.url, required super.userAgent, required super.identity, required super.format});
}

/// How a picture is coded.
enum PictureCodec { h264, vp9, av1 }

/// One of the pictures YouTube has of a video.
final class PictureFormat {
  const PictureFormat._(this.codec, this._format);
  final PictureCodec codec;
  final Misc.Format _format;

  int get width => _format.width!;
  int get height => _format.height!;
  double get fps => (_format.fps ?? 30).toDouble();

  /// Bits a second.
  int get bitrate => (_format.average_bitrate ?? _format.bitrate).round();
  int? get bytes => _format.content_length;
}

/// A video ready to download: its metadata and its audio stream.
final class Media {
  Media._({
    required this.id,
    required this.title,
    required this.description,
    required this.publishedAt,
    required this.durationSeconds,
    required this.contentType,
    required this.audio,
    required this._yt,
    required this._playback,
    required this._client,
    required this._fallback,
  });

  final String id;
  final String title;
  final String description;
  final DateTime publishedAt;
  final int? durationSeconds;

  /// `audio/mp4` (AAC, preferred) or `audio/webm` (Opus).
  final String contentType;
  MediaStream audio;
  Innertube _yt;
  YT.VideoInfo _playback;
  InnerTubeClient _client;
  final List<InnerTubeClient> _fallback;

  /// The formats whose addresses the media server refused.
  final _refused = Set<Misc.Format>.identity();
}

/// YouTube turning this network away from its captions for a while: too
/// many asked from its address (a VPN's or a shared one).
final class CaptionsRefused implements Exception {
  const CaptionsRefused();

  @override
  String toString() => 'YouTube refused captions to this network (HTTP 429)';
}

/// What plays a video, from one player response: its sound, and the pictures
/// there are of it ([YouTube.picture]).
final class Playback {
  Playback._(
    this._yt,
    this._id,
    this.audio,
    this.contentType,
    this.pictures,
    this._cpn,
    this._client, {
    this.captions = const [],
    this.spoken,
    this.description = '',
    this.publishedAt,
  });
  final MediaStream audio;
  final String contentType;

  /// Sharpest first.
  final List<PictureFormat> pictures;

  /// Its caption tracks, which came with it, and the language of its sound
  /// as recorded (not a dub's), when YouTube says.
  final List<YT.CaptionTrackData> captions;
  final String? spoken;

  /// What the player response said of the video itself, when present.
  final String description;
  final DateTime? publishedAt;
  final Innertube _yt;
  final String _id;
  final String _cpn;
  final InnerTubeClient _client;
}

/// What a video's page says of it.
typedef VideoDetails = ({String? title, String description, DateTime publishedAt, List<Chapter> chapters});

/// The video itself can't play anywhere — private, removed, live, or for
/// channel members only — so the installed app wouldn't play it either.
final class VideoUnavailable implements Exception {
  const VideoUnavailable(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// YouTube turning away the address it was asked from: the listener's own in
/// the installed app, Listenjar's server's in a browser, which every listener
/// there shares and YouTube turns away far sooner (ui.dart's [wantsApp]).
sealed class YouTubeRefusal implements Exception {
  const YouTubeRefusal();

  static const _rateLimited = 'YouTube is rate-limiting this computer';
  static const _mediaUnavailable = 'YouTube refused the media stream';
  static const _signInRequired = 'YouTube wants a signed-in account';
  static const _accountRefused = 'YouTube refused the signed-in account';

  /// Whether [error] is one, or the text of one kept, as a show's last
  /// refresh is (library.dart).
  static bool among(Object? error) => switch (error) {
    YouTubeRefusal() => true,
    final String text => [_rateLimited, _mediaUnavailable, _signInRequired, _accountRefused].any(text.startsWith),
    _ => false,
  };
}

/// Whether the way past [error], or the text of one kept, is signing in to
/// YouTube (youtube_sign_in.dart). A browser can't.
bool wantsYouTube(Object? error) => !kIsWeb && switch (error) {
  SignInRequired(:final signedIn) => !signedIn,
  final String text => text.startsWith(YouTubeRefusal._signInRequired),
  _ => false,
};

/// What the listener reads of an [error] that [wantsYouTube].
String youTubeSignInNote(Object? error) => _botCheck.hasMatch('$error')
  ? 'YouTube asks you to sign in to confirm you’re not a bot.'
  : 'YouTube shows this only to people who are signed in.';

/// The same, under a title that says "Sign in to YouTube".
String youTubeSignInWhy(Object? error) => _botCheck.hasMatch('$error')
  ? 'It asks you to confirm you’re not a bot.'
  : 'It shows this only to people who are signed in.';

/// The same, short enough for the mini player on a phone and a Library tile.
const youTubeSignInShort = 'Needs YouTube sign-in';

/// Whether [error] is a YouTube failure in a browser that the installed app
/// avoids: YouTube refusals, Innertube/runtime errors, stream or caption
/// errors, or any other failure from a YouTube operation ([youtube]). Never
/// for a video that is itself private, removed, or live ([VideoUnavailable]),
/// a Cloudflare human check ([notAPerson]), or a plan gate.
bool wantsApp(Object? error, {bool youtube = false}) {
  if (!kIsWeb || error == null) return false;
  if (error is VideoUnavailable || notAPerson(error)) return false;
  if (error is StateError && error.message.contains('takes a plan')) return false;
  if (error is String && error.contains('takes a plan')) return false;
  return youtube ||
    YouTubeRefusal.among(error) ||
    error is CaptionsRefused ||
    error is InnertubeError ||
    error is BundleError ||
    _youTubeTechnicalError(error);
}

bool _youTubeTechnicalError(Object error) {
  final text = switch (error) {
    StateError(:final message) => message,
    HttpException(:final message) => message,
    final String s => s,
    _ => null,
  };
  return text != null && text.contains('YouTube');
}

/// What a browser says of a YouTube refusal that [wantsApp].
const refusedInBrowser = 'YouTube won’t answer Listenjar in a browser right now. The app asks YouTube from your own device.';

/// What a browser says of any other YouTube failure that [wantsApp].
const youtubeFailedInBrowser = 'YouTube isn’t working in this browser. The app asks YouTube from your own device.';

/// Headline and recovery detail for a browser YouTube failure ([wantsApp]).
({String headline, String detail}) browserYouTubeCopy(Object? error) => switch (error) {
  final e when YouTubeRefusal.among(e) || e is CaptionsRefused => (
    headline: 'YouTube won’t answer Listenjar in a browser right now.',
    detail: 'The app asks YouTube from your own device.',
  ),
  _ => (
    headline: 'YouTube isn’t working in this browser.',
    detail: 'The app asks YouTube from your own device.',
  ),
};

/// Single-line plain note for a browser YouTube failure ([wantsApp]).
String browserYouTubeNote(Object? error) {
  final (:headline, :detail) = browserYouTubeCopy(error);
  return '$headline $detail';
}

/// YouTube says this computer is asking too often; nothing more will work
/// until a later sync.
final class RateLimited extends YouTubeRefusal {
  const RateLimited(this.reason);
  final String reason;
  @override
  String toString() => '${YouTubeRefusal._rateLimited}: $reason';
}

/// YouTube's media server refused a stream (HTTP 403): try another.
final class MediaUnavailable extends YouTubeRefusal {
  const MediaUnavailable();
  @override
  String toString() => YouTubeRefusal._mediaUnavailable;
}

final _botCheck = RegExp(r'\bbot\b', caseSensitive: false);

/// The video needs a signed-in YouTube account.
final class SignInRequired extends YouTubeRefusal {
  const SignInRequired(this.reason, {this.signedIn = false});
  final String reason;

  /// Whether YouTube refused the listener's own account too: signing in to it
  /// is no way out.
  final bool signedIn;

  /// Whether YouTube asked to confirm the session isn't a bot (as opposed to
  /// a video that requires a signed-in account, such as age-restricted).
  bool get botCheck => _botCheck.hasMatch(reason);

  @override
  String toString() => '${signedIn ? YouTubeRefusal._accountRefused : YouTubeRefusal._signInRequired}: $reason';
}

const _liveReason = 'It’s live or yet to start, and plays here once it has ended';

/// Why a live stream that just ended doesn't download yet: until YouTube has
/// processed it, its media servers send it as live segments, with no length.
/// It streams meanwhile (StreamServer).
const processingReason = 'This live stream just ended, and YouTube is still processing it. Try again in an hour or so';
const _rateLimitNotice = "This content isn't available, try again later";
const _maximumPlaylistPages = 10000;

/// Pages with no video the listing hasn't had, one after another, that mean
/// YouTube pages in a circle.
const _repeatedPages = 3;

/// The client that replaces a playback client whose player response says
/// the video is unplayable.
const _unplayableAlternative = {InnerTubeClient.WEB_EMBEDDED: InnerTubeClient.WEB_CREATOR, InnerTubeClient.VISIONOS: InnerTubeClient.TV};

/// The clients that ask as the listener's account in place of the playback
/// client, which takes no browser's cookies: the TV app's, in turn.
const _accountPlayback = [InnerTubeClient.TV_DOWNGRADED, InnerTubeClient.TV];

/// What YouTube's web pages and API are asked with for the listener's account:
/// always the same, as one browser would be.
const _accountAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36';

/// YouTube has nobody signed in with the cookies its sign-in page left.
final class YouTubeSignInFailed implements Exception {
  const YouTubeSignInFailed();
  @override
  String toString() => 'YouTube didn’t sign you in';
}

/// What a player request came to: which YouTube.js asked, as which client,
/// what YouTube answered and [at] when, or the [reason] the video is
/// unavailable.
typedef _Answer = ({Innertube yt, InnerTubeClient client, YT.VideoInfo? info, String? reason, DateTime at});

/// YouTube for the app's whole life: one session, started on first use (or
/// by [warmUp] at launch) and shared by everything that asks YouTube. A
/// failed start is tried again on the next call; [restart] replaces a
/// rate-limited session. Each session runs the newest YouTube.js the app has
/// (youtubejs_updates.dart); [watchReleases] moves to newer ones as the fork
/// releases them.
final class YouTubeService {
  // Connections outlive the listener's thinking between requests, so the
  // next press of play doesn't wait for a TLS handshake; YouTube keeps them
  // longer than this.
  final _http = HttpClient()
    ..userAgent = null
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(minutes: 2);
  final _life = CancellationToken();
  final bundles = YouTubeJsUpdates();

  /// The listener's own YouTube account.
  final account = YouTubeAccount();
  YouTube? _session;
  Future<YouTube>? _starting;

  /// Whether [warmUp] may start it: not in a browser that would have to show
  /// Cloudflare's box for that (platform_start_web.dart sets it).
  static Future<bool> Function() mayWarmUp = () async => true;

  /// Starts the session now, so the first search doesn't wait for it; [wanted]
  /// by the listener, through Cloudflare's check if need be.
  void warmUp({bool wanted = false}) => unawaited(_warmUp(wanted).onError((_, _) {}));

  Future<void> _warmUp(bool wanted) async {
    if (wanted || await mayWarmUp()) await session(_life);
  }

  /// The listener has a YouTube account: gets ready to play as it now, which
  /// takes from seconds to half a minute after YouTube releases a player
  /// ([YouTube._ensurePlayer]), or their first video would wait for that.
  void warmUpAccount() =>
    unawaited(session(_life).then((session) => session._cacheTvPlayer()).then<void>((_) {}, onError: (_) {}));

  /// Checks for YouTube.js releases hourly; once one verifies, the session
  /// goes on with it.
  void watchReleases() => bundles.watch((release) async {
    // A session starting now runs the bundle before this one.
    await _starting?.then<void>((_) {}, onError: (_) {});
    try {
      await _session?.startOver(_life, bundle: release.source);
    } on BundleError catch (e) {
      await bundles.reject(release, e);
    }
  });

  Future<YouTube> session(CancellationToken token) async {
    if (_session case final session?) return session;
    final starting = _starting ??= traced(_log, 'start session', _start)
      .then((session) => _session = session)
      .whenComplete(() => _starting = null);
    return starting.asCancellable(token);
  }

  /// A session with the newest bundle, else, should that one not evaluate,
  /// the built-in one.
  Future<YouTube> _start() async {
    final release = await bundles.bundle();
    if (release == null) return YouTube.start(_http, account, _life);
    try {
      return await YouTube.start(_http, account, _life, bundle: release.source);
    } on BundleError catch (e) {
      await bundles.reject(release, e);
      return YouTube.start(_http, account, _life);
    }
  }

  /// Signs in to YouTube with the [cookie]s its sign-in page left
  /// (youtube_sign_in.dart), once youtube.com says whose they are. Throws
  /// [YouTubeSignInFailed] when they're nobody's.
  Future<void> signIn(String cookie, CancellationToken token) async {
    final who = await (await session(token)).whose(cookie, token);
    if (who == null) throw const YouTubeSignInFailed();
    token.throwIfCancelled();
    final now = DateTime.now();
    await account.signIn(YouTubeSignedIn(
      cookie: who.cookie,
      since: now,
      rotated: now,
      accountIndex: who.account_index,
      onBehalfOfUser: who.on_behalf_of_user,
      visitorData: who.visitor_data,
    ));
  }

  /// The app was asleep: whatever its connections were, they may be gone.
  void wake() => closeIdle(_http);

  /// Has the session start YouTube.js over, or goes on as it is where that
  /// fails.
  Future<void> restart() async {
    try {
      await _session?.startOver(_life);
    } on CancelledException {
      // The app is closing.
    } catch (e) {
      _log.info('Couldn’t start YouTube.js over', e);
    }
  }

  Future<void> close() async {
    _life.cancel();
    bundles.close();
    final session = _session;
    _session = null;
    await session?.close().catchError((_) {});
    _http.close(force: true);
  }
}

/// One YouTube session: one YouTube.js runtime, reused for every request.
final class YouTube {
  YouTube._(this._innertube, this._create, this._bundle, this._cache, this._account, this._fetch, this._life) {
    _account.state.addListener(_accountChanged);
  }

  /// Replaced by [_renew] when YouTube takes this one for a bot, and by
  /// [startOver].
  Innertube _innertube;
  var _generation = 0;

  /// Opens a YouTube.js of a bundle, null for the built-in one.
  final Future<Innertube> Function(Uint8List? bundle, {required bool player, YouTubeSignedIn? account}) _create;

  /// The bundle [_innertube] runs.
  Uint8List? _bundle;

  /// Opens another YouTube.js like [_innertube], with its JavaScript player
  /// or without, signed in to [account] if given.
  Future<Innertube> _open({required bool player, YouTubeSignedIn? account}) => _create(_bundle, player: player, account: account);

  /// Where YouTube.js keeps the session data, and with it who YouTube takes
  /// this session for, for as long as nothing removes it.
  final UniversalCache _cache;
  final YouTubeAccount _account;
  final Fetch _fetch;

  /// The service's, which ends with the app.
  final CancellationToken _life;

  /// Without a signed-in cookie, visionOS gives plain, unthrottled streams,
  /// without the JavaScript player.
  static const _playbackClient = InnerTubeClient.VISIONOS;

  /// The last rate limit: after it, no more player requests for a while.
  ({RateLimited reason, DateTime at})? _limited;
  static const _limitedFor = Duration(minutes: 3);

  /// Starts YouTube.js and opens a session. [http] carries every request.
  static Future<YouTube> start(HttpClient http, YouTubeAccount account, CancellationToken token, {Uint8List? bundle}) async {
    final timed = httpClientFetch(http, silence: silence);
    // YouTube's hosts are all behind the tunnel in a browser.
    Future<FetchResponse> fetch(FetchRequest request, CancellationToken token) async {
      await tunnelOpen().asCancellable(token);
      return timed(request, token);
    }
    final cache = UniversalCache(true, '${(await getApplicationCacheDirectory()).path}/youtube');
    Future<Innertube> create(Uint8List? bundle, {required bool player, YouTubeSignedIn? account}) => Innertube.create(
      bundle: bundle,
      lang: 'en',
      location: 'US',
      timezone: 'UTC',
      fail_fast: true,
      retrieve_player: player,
      // The session data and the parsed player, kept as YouTube.js keeps them:
      // an account's session data stays out, or nobody's would become its own.
      cache: cache,
      enable_session_cache: account == null,
      cookie: account?.cookie,
      account_index: account?.accountIndex,
      on_behalf_of_user: account?.onBehalfOfUser,
      visitor_data: account?.visitorData,
      user_agent: account == null ? null : _accountAgent,
      log: _logJs,
      fetch: (request, token) {
        final url = Uri.parse(request.url);
        if (!_allowedHost(url)) throw StateError('unexpected YouTube API host ${url.host}');
        return traced(
          _httpLog,
          '${request.method} ${url.host}${url.path}',
          () async {
            try {
              return await fetch(request, token);
            } on TimeoutException {
              closeIdle(http);
              rethrow;
            }
          },
          describe: (r) => '${r.status}, ${r.body.length} bytes',
        );
      },
      token: token,
    );
    final youtube = YouTube._(await create(bundle, player: false), create, bundle, cache, account, fetch, token);
    // Ready for the first request that needs it.
    unawaited(youtube._ensurePlayer(youtube._innertube, token).then<void>((_) {}, onError: (_) {}));
    return youtube;
  }

  /// Waits for [yt]'s JavaScript player, which requests as every client but
  /// [_playbackClient] need (its signature timestamp), as do scrambled
  /// streams. YouTube releases one every few days, at times two in turn, and
  /// analysing a new one keeps JavaScript busy for seconds: that goes on in a
  /// YouTube.js of its own, which leaves it in the cache, so the session
  /// starts without it and answers meanwhile.
  Future<void> _ensurePlayer(Innertube yt, CancellationToken token) {
    if (yt.session.player != null) return Future.value();
    final loading = _loadingPlayer[yt] ??= () async {
      final id = await _retrievePlayerId();
      if (yt.session.player != null) return;
      try {
        await yt.createPlayer(id);
      } catch (e) {
        if (_playerId == id && !(e is StateError && e.message == 'YouTube runtime closed')) _playerId = null;
        rethrow;
      }
    }().whenComplete(() => _loadingPlayer[yt] = null);
    return loading.asCancellable(token);
  }

  /// The same for the TV clients' own player, which [yt], signed in, asks
  /// with ([_accountPlayback]).
  Future<void> _ensureTvPlayer(Innertube yt, CancellationToken token) {
    if (yt.session.tv_player != null) return Future.value();
    final loading = _loadingTvPlayer[yt] ??= () async {
      await yt.createPlayer(await _cacheTvPlayer(), variant: PlayerVariant.tv);
    }().whenComplete(() => _loadingTvPlayer[yt] = null);
    return loading.asCancellable(token);
  }

  /// Leaves the TV clients' player in the cache, and says which it is.
  Future<String> _cacheTvPlayer() => _cachingTvPlayer ??= () async {
    final id = await _retrievePlayerId();
    if (_tvPlayerId != id) {
      await traced(_log, 'retrieve TV player', () async {
        final other = await _open(player: false);
        try {
          await other.createPlayer(id, variant: PlayerVariant.tv, token: _life);
        } finally {
          await other.close();
        }
      });
      _tvPlayerId = id;
    }
    return id;
  }().whenComplete(() => _cachingTvPlayer = null);

  /// The player whose TV clients' half is in the cache.
  String? _tvPlayerId;
  Future<String>? _cachingTvPlayer;
  final _loadingTvPlayer = Expando<Future<void>>();

  Future<String> _retrievePlayerId() {
    if (_playerId case final id?) return Future.value(id);
    return _retrieving ??= traced(_log, 'retrieve player', () async {
      final other = await _open(player: true);
      final String id;
      try {
        id = other.session.player!.player_id;
      } finally {
        await other.close();
      }
      return _playerId = id;
    }).whenComplete(() => _retrieving = null);
  }

  String? _playerId;
  Future<String>? _retrieving;
  final _loadingPlayer = Expando<Future<void>>();

  /// Operations currently running on each runtime; a healthy runtime replaced
  /// by [_renew] stays open until its active operations finish instead of
  /// aborting in-flight multi-step flows (such as browse -> Playlist.create).
  final _active = <Innertube, int>{};
  final _retired = <Innertube>{};

  Future<T> _withRuntime<T>(Innertube yt, Future<T> Function(Innertube yt) body) async {
    _active[yt] = (_active[yt] ?? 0) + 1;
    try {
      return await body(yt);
    } finally {
      final left = (_active[yt] ?? 1) - 1;
      if (left <= 0) {
        _active.remove(yt);
        if (_retired.remove(yt)) unawaited(yt.close().then<void>((_) {}, onError: (_) {}));
      } else {
        _active[yt] = left;
      }
    }
  }

  void _retire(Innertube old, {required bool closeNow}) {
    if (closeNow || (_active[old] ?? 0) == 0) {
      _retired.remove(old);
      unawaited(old.close().then<void>((_) {}, onError: (_) {}));
    } else {
      _retired.add(old);
    }
  }

  /// When the session last became someone new to YouTube, or its JavaScript
  /// runtime was restarted after faulting, and that going on now.
  DateTime? _renewed;
  DateTime? _restarted;
  Future<void>? _replacing;

  /// A session that YouTube bot-checked is no sooner replaced than this: a
  /// check on the address itself meets the next one too, and new sessions
  /// one after another are what a bot looks like.
  static const _renewEvery = Duration(minutes: 10);
  static const _restartEvery = Duration(minutes: 1);

  /// After a bot check: starts over as someone YouTube hasn't met, since the
  /// session data YouTube.js keeps would otherwise be checked for good, in
  /// a browser above all, where every listener asks from the one address
  /// and only this tells them apart. False when that was done lately, and
  /// the check stands.
  Future<bool> _renew(CancellationToken token, {Innertube? expected}) => _replaceSession(
    'renew session',
    dropSession: true,
    letFinish: true,
    last: _renewed,
    cooldown: _renewEvery,
    mark: (at) => _renewed = at,
    token: token,
    expected: expected,
  );

  /// Replaces a faulted or out-of-memory QuickJS runtime with a fresh one,
  /// keeping the cached session data intact.
  Future<bool> _restart(CancellationToken token, {Innertube? expected}) => _replaceSession(
    'restart runtime',
    dropSession: false,
    letFinish: false,
    last: _restarted,
    cooldown: _restartEvery,
    mark: (at) => _restarted = at,
    token: token,
    expected: expected,
  );

  /// Goes on with a YouTube.js started afresh, of [bundle] if given. Whoever
  /// holds this session keeps it, and what runs on the YouTube.js before
  /// finishes there. Throws when the new one doesn't start ([BundleError]
  /// when it's [bundle] that doesn't), and goes on as it was.
  Future<void> startOver(CancellationToken token, {Uint8List? bundle}) async {
    while (_replacing != null) {
      await _replacing?.then<void>((_) {}, onError: (_) {});
    }
    token.throwIfCancelled();
    await _replaceSession('start over', dropSession: false, letFinish: true, bundle: bundle, token: token);
    _limited = null;
    if (_signedIn case (:final yt, account: _)) _dropAccount(yt);
  }

  /// Replaces [_innertube], with one of another [bundle] if given, no sooner
  /// than [cooldown] after the [last] time. What runs on the one before
  /// finishes there if [letFinish].
  Future<bool> _replaceSession(
    String label, {
    required bool dropSession,
    required bool letFinish,
    Uint8List? bundle,
    DateTime? last,
    Duration cooldown = Duration.zero,
    void Function(DateTime at)? mark,
    required CancellationToken token,
    Innertube? expected,
  }) async {
    if (_replacing case final replacing?) {
      await replacing.asCancellable(token);
      return true;
    }
    // Another caller already replaced the runtime [expected]; retry on the
    // fresh one instead of tearing it down.
    if (expected != null && !identical(_innertube, expected)) return true;
    if (last != null && DateTime.now().difference(last) < cooldown) return false;
    final replacing = _replacing = traced(_log, label, () async {
      // It opens a YouTube.js from the same session data unless dropSession.
      await _retrieving?.then<void>((_) {}, onError: (_) {});
      // Another bundle analyses the player for itself ([_ensurePlayer]).
      final playerId = bundle != null ? null : _playerId ?? _innertube.session.player?.player_id;
      if (dropSession) await _cache.remove(_sessionData);
      final fresh = await _create(bundle ?? _bundle, player: false);
      if (bundle != null) {
        _bundle = bundle;
        _playerId = _tvPlayerId = null;
      }
      if (playerId != null && playerId.isNotEmpty) {
        try {
          await fresh.createPlayer(playerId);
        } catch (e) {
          _log.fine('Restoring cached YouTube player on new runtime failed', e);
        }
      }
      final old = _innertube;
      _innertube = fresh;
      _generation++;
      _playbacks.clear();
      _recentPlaybackInfo.clear();
      _playbackInfos.clear();
      _retire(old, closeNow: !letFinish);
      if (bundle != null) unawaited(_ensurePlayer(fresh, _life).then<void>((_) {}, onError: (_) {}));
    }).whenComplete(() {
      mark?.call(DateTime.now());
      _replacing = null;
    });
    await replacing.asCancellable(token);
    return true;
  }

  static bool _runtimeFault(InnertubeError e) =>
    e.message.contains('out of memory') ||
    e.message.contains('QuickJS allocation failed') ||
    e.message.contains('YouTube runtime stopped') ||
    (e.cause == null && e.name == 'Error' && (e.message == 'null' || e.message == 'Error: null'));

  /// Runs [body] on one pinned runtime, keeping a retired healthy runtime open
  /// until it finishes and restarting on an OOM or stopped engine; retries once
  /// when [retry] is true and safe (no handle bound to an older runtime).
  Future<T> _recover<T>(
    CancellationToken token,
    Future<T> Function(Innertube yt) body, {
    bool retry = true,
    Innertube? runtime,
  }) async {
    if (runtime == null) {
      if (_replacing case final replacing?) await replacing.asCancellable(token);
    }
    final before = runtime ?? _innertube;
    Future<T> run(Innertube yt) => _withRuntime(yt, body);
    try {
      return await run(before);
    } on InnertubeError catch (e) {
      if (!_runtimeFault(e)) rethrow;
      if (!identical(_innertube, before)) {
        if (_retired.remove(before)) unawaited(before.close().then<void>((_) {}, onError: (_) {}));
        if (!retry) rethrow;
        if (_replacing case final replacing?) await replacing.asCancellable(token);
        return run(_innertube);
      }
      if (!retry) {
        unawaited(_restart(CancellationToken(), expected: before).then<void>((_) {}, onError: (_) {}));
        rethrow;
      }
      final bool restarted;
      try {
        restarted = await _restart(token, expected: before);
      } on CancelledException {
        rethrow;
      } catch (_) {
        throw e;
      }
      if (!restarted) rethrow;
      return run(_innertube);
    } on StateError catch (e) {
      if (e.message != 'YouTube runtime closed' || identical(_innertube, before) || !retry) rethrow;
      if (_replacing case final replacing?) await replacing.asCancellable(token);
      return run(_innertube);
    }
  }

  /// YouTube.js's key for the session data in its cache (Session.ts).
  static const _sessionData = 'innertube_session_data';

  /// The YouTube.js signed in to the listener's account, once a video needed
  /// it, and the cookies it has.
  ({Innertube yt, YouTubeSignedIn account})? _signedIn;
  Future<Innertube?>? _signingIn;

  /// When YouTube last took this device for a bot and showed the listener's
  /// account the video: for a while it's asked first, or every video would be
  /// refused before it's shown.
  DateTime? _checked;
  static const _checkedFor = Duration(minutes: 10);

  /// How often Google wants an account's cookies replaced: it signs out a
  /// copy that stops asking. An open YouTube tab asks as often; here it's
  /// asked with the first request after so long, since a phone's app sleeps.
  static const _rotateEvery = Duration(minutes: 10);
  static const _rotateAgain = Duration(minutes: 1);
  DateTime? _rotationTried;

  /// Whether [page] can be read on from ([nextPage]): its YouTube.js, which
  /// holds what comes next, is replaced now and then.
  bool goesOn(ListingPage page) => _goesOn(page._yt);

  /// The same of a channel's playlists ([nextPlaylists]).
  bool playlistsGoOn(PlaylistsPage page) => _goesOn(page._yt);

  bool _goesOn(Innertube? yt) => yt == null || _current(yt);

  /// Whether [yt] is one requests are made with now: this session's, or the
  /// account's.
  bool _current(Innertube yt) => identical(yt, _innertube) || identical(yt, _signedIn?.yt);

  /// Whether the listener has a YouTube account to ask as.
  Future<bool> _hasAccount() async => await _account.read() is YouTubeSignedIn;

  /// Whose [cookie] is, as youtube.com says.
  Future<CookieAccount?> whose(String cookie, CancellationToken token) => traced(
    _log,
    'check account',
    () => _recover(token, (yt) => yt.getCookieAccount(cookie, user_agent: _accountAgent, token: token)),
    describe: (who) => who == null ? 'signed out' : 'signed in',
  );

  /// Signed in, out, or in as another: what was found as the one before goes.
  void _accountChanged() {
    final signedIn = _signedIn;
    if (signedIn != null) {
      if (_account.state.value case YouTubeSignedIn(:final since) when since == signedIn.account.since) return;
      _dropAccount(signedIn.yt);
    }
    _checked = null;
    _confirming?.cancel();
    _vouched = null;
    _playbacks.clear();
    _recentPlaybackInfo.clear();
  }

  void _dropAccount(Innertube yt, {bool closeNow = false}) {
    if (identical(yt, _signedIn?.yt)) _signedIn = null;
    _retire(yt, closeNow: closeNow);
  }

  /// Runs [body] as the listener's account, which there is ([_hasAccount]).
  Future<T> _asAccount<T>(CancellationToken token, Future<T> Function(Innertube yt) body) async {
    final yt = await (_signingIn ??= _openAccount().whenComplete(() => _signingIn = null)).asCancellable(token);
    if (yt == null) throw const SignInRequired('Signed out of YouTube');
    try {
      return await _withRuntime(yt, (yt) async {
        try {
          return await body(yt);
        } finally {
          await _keepCookies(yt);
        }
      });
    } on InnertubeError catch (e) {
      if (_runtimeFault(e)) _dropAccount(yt, closeNow: true);
      rethrow;
    }
  }

  Future<Innertube?> _openAccount() async {
    bool due(YouTubeSignIn account) => account is YouTubeSignedIn && DateTime.now().difference(account.rotated) > _rotateEvery;
    var account = await _account.read();
    if (_signedIn == null || due(account)) account = await _account.read(again: true);
    if (_signedIn case (:final yt, account: final had) when account is! YouTubeSignedIn || had.cookie != account.cookie) _dropAccount(yt);
    if (account is! YouTubeSignedIn) return null;
    var signedIn = _signedIn;
    if (signedIn == null) {
      final opened = account;
      final yt = await traced(_log, 'open account', () => _open(player: false, account: opened));
      // Signed out, or in as another, while it opened.
      if (_account.state.value case YouTubeSignedIn(:final since) when since == opened.since) {
        signedIn = _signedIn = (yt: yt, account: opened);
      } else {
        await yt.close();
        return null;
      }
    }
    if (due(account)) await _rotate(signedIn.yt);
    return signedIn.yt;
  }

  /// Asks Google for new cookies, no sooner than a minute after the last time.
  Future<void> _rotate(Innertube yt) async {
    if (_rotationTried case final tried? when DateTime.now().difference(tried) < _rotateAgain) return;
    _rotationTried = DateTime.now();
    try {
      final known = await traced(_log, 'rotate cookies', yt.rotateCookies, describe: (known) => known ? 'replaced' : 'not known');
      await _keepCookies(yt, rotated: known);
      if (!known) unawaited(_doubt());
    } on InnertubeError catch (e) {
      // Those it has work for hours yet.
      _log.info('Couldn’t rotate the YouTube account’s cookies', e);
    }
  }

  /// Keeps the cookies YouTube replaced as it answered [yt].
  Future<void> _keepCookies(Innertube yt, {bool rotated = false}) async {
    final String? cookie;
    try {
      cookie = await yt.getCookie();
    } catch (_) {
      // Its runtime stopped: what's kept stays.
      return;
    }
    final signedIn = _signedIn;
    if (signedIn == null || !identical(signedIn.yt, yt) || cookie == null || cookie == signedIn.account.cookie && !rotated) return;
    final account = signedIn.account.copyWith(cookie: cookie, rotated: rotated ? DateTime.now() : null);
    _signedIn = (yt: yt, account: account);
    await _account.refresh(account);
  }

  /// When youtube.com last said the account is signed in.
  DateTime? _vouched;
  Future<void>? _doubting;
  CancellationToken? _confirming;

  /// Google or YouTube doesn't know the account. That can be a hiccup of
  /// theirs: it's signed out once youtube.com says so twice, a minute apart.
  Future<void> _doubt() => _doubting ??= () async {
    if (_vouched case final at? when DateTime.now().difference(at) < _checkedFor) return;
    final token = _confirming = CancellationToken();
    try {
      if (await _signedInStill(token)) return;
      await Future<void>.delayed(_rotateAgain).asCancellable(token);
      if (_signedIn case final signedIn?) await _rotate(signedIn.yt);
      if (await _signedInStill(token)) return;
      _log.info('YouTube signed the account out');
      await _account.signOut(byYouTube: true);
    } on CancelledException {
      // Signed out or in here meanwhile, or the session is closing.
    } catch (e) {
      _log.info('Couldn’t check the YouTube account', e);
    }
  }().whenComplete(() => _doubting = null);

  Future<bool> _signedInStill(CancellationToken token) async {
    final account = _account.state.value;
    if (account is! YouTubeSignedIn) return true;
    final who = await whose(account.cookie, token);
    if (who == null) return false;
    _vouched = DateTime.now();
    // What it replaced meanwhile, the next request takes up.
    if (identical(_account.state.value, account)) await _account.refresh(account.copyWith(cookie: who.cookie));
    return true;
  }

  Future<void> close() async {
    _account.state.removeListener(_accountChanged);
    _confirming?.cancel();
    _playbacks.clear();
    _recentPlaybackInfo.clear();
    _playbackInfos.clear();
    await _retrieving?.then<void>((_) {}, onError: (_) {});
    await _cachingTvPlayer?.then<void>((_) {}, onError: (_) {});
    await _replacing?.then<void>((_) {}, onError: (_) {});
    await _signingIn?.then<void>((_) {}, onError: (_) {});
    final all = {_innertube, ?_signedIn?.yt, ..._retired};
    _signedIn = null;
    _retired.clear();
    await Future.wait([for (final yt in all) yt.close()]);
  }

  /// The title and artwork of what the listener added, and for a channel
  /// its `/channel/UC…` URL.
  Future<Resolved> resolve(SourceRef source, CancellationToken token) =>
    traced(_log, 'resolve ${source.kind.name} ${source.id}', () => _resolve(source, token), describe: (r) => r.title);

  Future<Resolved> _resolve(SourceRef source, CancellationToken token) async {
    final id = source.id;
    switch (source.kind) {
      case SourceRefKind.video:
        final (:info, :reason, yt: _, client: _, at: _) = await _playerInfo(id, InnerTubeClient.WEB, token);
        if (reason != null) throw VideoUnavailable(reason);
        final title = info!.basic_info.title?.trim() ?? '';
        return Resolved(
          url: source.url,
          title: title.isEmpty ? 'YouTube video $id' : title,
          artworkUrl: _thumbnail(info.basic_info.thumbnail),
          description: info.basic_info.short_description ?? '',
          publishedAt: _publication(info, channel: false),
        );
      case SourceRefKind.playlist:
        return _recover(token, (yt) async {
          final page = await _playlistHead(yt, id, token);
          return Resolved(url: source.url, title: page.info.title ?? '', artworkUrl: _thumbnail(page.info.thumbnails));
        });
      case SourceRefKind.channel:
        final page = await _channel(source, token);
        return Resolved(
          url: 'https://www.youtube.com/channel/${page.id}',
          title: page.title,
          artworkUrl: page.artworkUrl,
          description: page.description,
        );
    }
  }

  /// The channel [source] is, and which tabs its page has.
  Future<ChannelPage> channel(SourceRef source, CancellationToken token) =>
    traced(_log, 'channel ${source.id}', () => _channel(source, token), describe: (c) => '${c.title}, ${c.tabs.map((t) => t.name).join(' ')}');

  Future<ChannelPage> _channel(SourceRef source, CancellationToken token) => _recover(token, (yt) async {
    // A handle, /c/ or /user/ link resolves to the channel's id first.
    var channelId = _channelUrl.firstMatch(source.url)?[1];
    if (channelId == null) {
      final endpoint = await yt.resolveURL(source.url, token: token);
      channelId = switch (endpoint.payload) {
        {'browseId': final String id} when id.startsWith('UC') => id,
        _ => throw StateError('Not a YouTube channel: ${source.url}'),
      };
    }
    final channel = await yt.getChannel(channelId, token: token);
    final metadata = channel.metadata;
    final resolved = (metadata.external_id ?? '').isNotEmpty ? metadata.external_id! : channelId;
    if (!youtubeChannelId.hasMatch(resolved)) throw StateError('YouTube returned no channel for ${source.url}');
    final title = metadata.title?.trim() ?? '';
    return ChannelPage._(
      id: resolved,
      title: title.isEmpty ? resolved : title,
      description: metadata.description?.trim() ?? '',
      artworkUrl: _thumbnail(metadata.avatar.isNotEmpty ? metadata.avatar : metadata.thumbnail),
      tabs: {
        for (final tab in ChannelTab.values)
          // Podcasts and courses list among the playlists too.
          if (channel.tab_urls.contains(tab.slug) || tab == ChannelTab.playlists && channel.tab_urls.any(const {'podcasts', 'courses'}.contains)) tab,
      },
      channel: channel,
      yt: yt,
    );
  });

  /// The first page of [channel]'s playlists, with the ones it calls podcasts
  /// first, or of its releases.
  Future<PlaylistsPage> firstPlaylists(ChannelPage channel, ChannelTab tab, CancellationToken token) => traced(
    _log,
    '${tab.slug} of ${channel.id}',
    () async {
      Future<PlaylistsPage> load(Innertube yt, YT.Channel ch) async {
        final urls = ch.tab_urls;
        Future<YT.Feed?> read(String slug) async => urls.contains(slug) ? await ch.getTabByURL(slug, token: token) : null;
        if (tab != ChannelTab.playlists) return _playlistsPage(yt, await read(tab.slug));
        final [first, all] = await Future.wait([read('podcasts'), read('playlists')]);
        final podcasts = <SearchResult>[];
        for (var page = first; page != null; page = page.has_continuation ? await page.getContinuation(token: token) : null) {
          final found = _playlistsPage(yt, page).playlists;
          podcasts.addAll(found);
          if (found.isEmpty) break;
        }
        // A channel with courses alone.
        final rest = _playlistsPage(yt, all ?? await read('courses'));
        return PlaylistsPage._(_once([...podcasts, ...rest.playlists]), rest._next, yt);
      }

      if (identical(channel._yt, _innertube)) {
        try {
          return await _recover(token, runtime: channel._yt, retry: false, (yt) => load(yt, channel._channel));
        } on StateError catch (e) {
          if (e.message != 'YouTube runtime closed' || identical(_innertube, channel._yt)) rethrow;
        }
      }
      return _recover(token, (yt) async => load(yt, await yt.getChannel(channel.id, token: token)));
    },
    describe: (page) => '${page.playlists.length} playlists',
  );

  /// The page after [page], which has [PlaylistsPage.more]; it may hold
  /// playlists listed before.
  Future<PlaylistsPage> nextPlaylists(PlaylistsPage page, CancellationToken token) => traced(
    _log,
    'next playlists',
    () => _recover(token, runtime: page._yt, retry: false, (yt) async => _playlistsPage(yt, await page._next!.getContinuation(token: token))),
    describe: (page) => '${page.playlists.length} playlists',
  );

  static PlaylistsPage _playlistsPage(Innertube yt, YT.Feed? feed) => PlaylistsPage._(
    _once([
      for (final node in feed?.playlists ?? const <YTNodes.YTNode>[])
        if (_searchResult(node) case final found? when found.kind == SourceRefKind.playlist) found,
    ]),
    (feed?.has_continuation ?? false) ? feed : null,
    (feed?.has_continuation ?? false) ? yt : null,
  );

  static List<SearchResult> _once(List<SearchResult> found) {
    final seen = <String>{};
    return [for (final r in found) if (seen.add(r.id)) r];
  }

  /// What [id]'s page says of it, whether it plays or not.
  Future<VideoPage> video(String id, CancellationToken token) async {
    final (:info, :reason, yt: _, client: _, at: _) = await _playerInfo(id, InnerTubeClient.WEB, token, anyway: true);
    final basic = info?.basic_info;
    final title = basic?.title?.trim() ?? '';
    final author = basic?.author?.trim() ?? '';
    final live = _liveOf(info);
    return VideoPage._(
      id: id,
      title: title.isEmpty ? null : title,
      channel: author.isEmpty ? null : author,
      channelId: _channelId(basic?.channel_id),
      description: basic?.short_description ?? '',
      publishedAt: info == null || live == LiveState.upcoming ? null : _published(info, channel: false),
      durationSeconds: live == null ? _seconds(basic?.duration) : null,
      artworkUrl: _thumbnail(basic?.thumbnail ?? const []),
      live: live,
      startsAt: live == LiveState.upcoming ? basic?.start_timestamp : null,
      unavailable: live == null ? reason : null,
    );
  }

  static LiveState? _liveOf(YT.VideoInfo? info) => switch (info?.basic_info) {
    final b? when b.is_upcoming == true => LiveState.upcoming,
    final b? when b.is_live == true => LiveState.live,
    _ => null,
  };

  /// A pasted link as search would list it: its title, thumbnail and, for a
  /// video, the channel, length and views.
  Future<SearchResult> lookup(SourceRef source, CancellationToken token) async {
    if (source.kind != SourceRefKind.video) {
      final resolved = await resolve(source, token);
      final id = source.kind == SourceRefKind.channel ? Uri.parse(resolved.url).pathSegments.last : source.id;
      return SearchResult(kind: source.kind, id: id, url: resolved.url, title: resolved.title, details: const [], thumbnailUrl: resolved.artworkUrl);
    }
    final (:info, :reason, yt: _, client: _, at: _) = await traced(_log, 'lookup video ${source.id}', () => _playerInfo(source.id, InnerTubeClient.WEB, token));
    if (info == null) throw reason != null ? VideoUnavailable(reason) : StateError('YouTube returned nothing for ${source.id}');
    final basic = info.basic_info;
    final title = basic.title?.trim() ?? '';
    final author = basic.author?.trim() ?? '';
    final seconds = _seconds(basic.duration);
    final live = _liveOf(info);
    return SearchResult(
      kind: SourceRefKind.video,
      id: source.id,
      url: 'https://www.youtube.com/watch?v=${source.id}',
      title: title.isEmpty ? 'YouTube video ${source.id}' : title,
      details: [
        if (author.isNotEmpty) author,
        if (basic.view_count case final views?) '${_compact(views)} views',
        if (live == null) ?reason,
      ],
      thumbnailUrl: _thumbnail(basic.thumbnail),
      badge: live == null && seconds != null && seconds > 0 ? _clock(seconds) : null,
      description: basic.short_description ?? '',
      publishedAt: live == LiveState.upcoming ? null : _published(info, channel: false),
      channelId: _channelId(basic.channel_id),
      live: live,
    );
  }

  /// What YouTube's search finds for [query] that can become a feed, in
  /// YouTube's order: no Shorts shelves or mixes. Of one [kind],
  /// YouTube is asked for that alone: among everything it finds, nearly all
  /// are videos.
  Future<List<SearchResult>> search(String query, CancellationToken token, {SourceRefKind? kind}) async {
    final type = switch (kind) {
      null => null,
      SourceRefKind.video => SearchType.video,
      SourceRefKind.channel => SearchType.channel,
      SourceRefKind.playlist => SearchType.playlist,
    };
    final search = await traced(
      _log,
      'search “$query”${kind == null ? '' : ' for ${kind.name}s'}',
      () => _recover(token, (yt) => yt.search(query, type: type, token: token)),
      describe: (s) => '${s.results.length} items',
    );
    final results = <SearchResult>[];
    final seen = <String>{};
    for (final item in search.results) {
      if (_searchResult(item) case final result? when (kind == null || result.kind == kind) && seen.add(result.url)) results.add(result);
    }
    return results;
  }

  /// What the source holds: every video of a playlist or a channel's uploads,
  /// or the one video. [pages] stops after that many pages of a playlist:
  /// enough for a channel's newest uploads, which list first. [enough] says so
  /// after each page, of the videos read so far.
  Future<Snapshot> snapshot(
    SourceRef source,
    CancellationToken token, {
    int? pages,
    bool Function(List<Video> read)? enough,
  }) => switch (source.kind) {
    SourceRefKind.video => _videoSnapshot(source.id, token),
    SourceRefKind.playlist || SourceRefKind.channel => _playlistSnapshot(_listId(source), token, pages, enough),
  };

  /// How a playlist or a channel's uploads look at a glance, at a sixth of
  /// [snapshot]'s bytes: the same as long as nothing was added, taken away or
  /// finished among the first. Null when YouTube doesn't say enough to tell.
  Future<String?> look(SourceRef source, CancellationToken token) => traced(
    _log,
    'look at ${source.kind.name} ${source.id}',
    () => _recover(token, (yt) => yt.actions.getPlaylistLook(_listId(source), token: token)),
    describe: (look) => look == null ? 'can’t tell' : '${look.length} characters',
  );

  Future<Snapshot> _videoSnapshot(String id, CancellationToken token) async {
    final info = (await _playerInfo(id, InnerTubeClient.WEB, token)).info;
    final title = info?.basic_info.title?.trim() ?? '';
    final published = info == null ? null : _published(info, channel: false);
    return Snapshot(
      title: title.isEmpty ? 'YouTube video $id' : title,
      artworkUrl: _thumbnail(info?.basic_info.thumbnail ?? const []),
      videos: [
        Video(
          id: id,
          title: title.isEmpty ? 'YouTube video $id' : title,
          durationSeconds: _seconds(info?.basic_info.duration),
          published: published == null ? null : (at: published, within: Duration.zero),
        ),
      ],
      canRemove: false,
    );
  }

  /// Which of [listed], videos of the channel [id]'s uploads, newest first,
  /// are Shorts: its uploads don't tell them from videos. Only those it isn't
  /// [known] of are asked for, and only if any is short enough: first the
  /// newest hundred Shorts at once, then the rest of the channel's Shorts as
  /// far as those that are left. With [first], only as far as that many
  /// that are none for sure: whoever wants the newest few needs no more.
  Future<Set<String>> shortsAmong(
    String id,
    List<Video> listed, {
    required bool Function(String id) known,
    int? first,
    required CancellationToken token,
  }) async {
    final asked = <String>[];
    var none = 0;
    for (final v in listed) {
      if (none == first) break;
      if (v.live != null || v.title == null) continue;
      if ((v.durationSeconds ?? 0) > longestShort || known(v.id)) {
        none++;
      } else {
        asked.add(v.id);
      }
    }
    if (asked.isEmpty) return const {};
    return traced(
      _log,
      'Shorts of $id among ${asked.length}',
      () => _recover(token, (yt) async {
        final order = {for (final (i, v) in listed.indexed) v.id: i};
        final found = <String>{};
        var left = asked;
        // What's newer than the oldest Short read, and not among them, is
        // none.
        void take(Iterable<String> shorts) {
          found.addAll(shorts);
          final oldest = shorts.map((s) => order[s] ?? -1).fold(-1, (a, b) => a > b ? a : b);
          left = [for (final v in left) if (!found.contains(v) && order[v]! > oldest) v];
        }

        final YT.Playlist newest;
        try {
          newest = await _browseList(yt, '${ChannelTab.shorts.list!}${id.substring(2)}', token);
        } on InnertubeError catch (e) {
          if (_noSuchList(e)) return const <String>{};
          rethrow;
        }
        take(newest.shorts.map(_shortId).nonNulls);
        // Fewer are all there are.
        if (left.isEmpty || newest.shorts.length < _shortsPage) return found;
        final channel = await yt.getChannel(id, token: token);
        if (!channel.tab_urls.contains(ChannelTab.shorts.slug)) return found;
        var page = await channel.getTabByURL(ChannelTab.shorts.slug, token: token);
        for (var read = 0; read < _maximumPlaylistPages; read++) {
          take(page.shorts.map(_shortId).nonNulls);
          if (left.isEmpty || !page.has_continuation || page.shorts.isEmpty) break;
          page = await page.getContinuation(token: token);
        }
        return found;
      }),
      describe: (found) => '${found.length} Shorts',
    );
  }

  /// Seconds: three minutes, and how YouTube rounds them.
  static const longestShort = 182;

  /// How many Shorts a playlist of a channel's lists, the newest.
  static const _shortsPage = 100;

  /// The first videos of a playlist or channel, about 20, as YouTube's
  /// mobile website lists them: a tenth of [firstPage]'s bytes, in a third
  /// of its time, but with no title or description. Empty when the
  /// YouTube.js running doesn't read that response.
  Future<List<Video>> firstVideos(SourceRef source, CancellationToken token) => traced(
    _log,
    'first videos of ${source.kind.name} ${source.id}',
    () async {
      final list = _lookedAt(source);
      try {
        return await _recover(token, (yt) async => _videos(await _browseList(yt, list, token, client: InnerTubeClient.MWEB)));
      } on InnertubeError catch (e) {
        if (tabOfList(list) != null && _noSuchList(e)) return const <Video>[];
        rethrow;
      }
    },
    describe: (videos) => '${videos.length} videos',
  );

  /// The first page of a playlist, a channel's videos or one of its other
  /// tabs ([tabOfList]), to look at: up to 100, with the rest asked for a
  /// page at a time ([nextPage]). A channel without any has none.
  Future<ListingPage> firstPage(SourceRef source, CancellationToken token) => traced(
    _log,
    'first page of ${source.kind.name} ${source.id}',
    () async {
      final list = _lookedAt(source);
      try {
        return await _recover(token, (yt) async => switch (tabOfList(list)) {
          (final channel, ChannelTab.shorts) => await _shortsOf(yt, channel, token),
          _ => _listingPage(yt, await _playlistHead(yt, list, token)),
        });
      } on InnertubeError catch (e) {
        if (tabOfList(list) != null && _noSuchList(e)) return const ListingPage._(videos: [], next: null);
        rethrow;
      }
    },
    describe: (page) => '${page.videos.length} videos',
  );

  /// The page after [page], which has [ListingPage.more].
  Future<ListingPage> nextPage(ListingPage page, CancellationToken token) => traced(
    _log,
    'next page',
    () => _recover(token, runtime: page._yt, retry: false, (_) => page._next!(token)),
    describe: (page) => '${page.videos.length} videos',
  );

  static ListingPage _listingPage(Innertube yt, YT.Playlist page) {
    final more = page.has_continuation && page.is_complete;
    return ListingPage._(
      title: page.info.title?.trim(),
      description: page.info.description?.trim(),
      artworkUrl: _thumbnail(page.info.thumbnails),
      owner: _owner(page),
      videos: _videos(page),
      next: more ? (token) async => _listingPage(yt, await page.getContinuation(token: token)) : null,
      yt: more ? yt : null,
    );
  }

  /// The channel of the playlist [source], whose own page doesn't say it: a
  /// release's artist, the first of several who make one together.
  Future<({String id, String name})?> playlistOwner(SourceRef source, CancellationToken token) => traced(
    _log,
    'owner of playlist ${source.id}',
    () => _recover(token, (yt) async => _ownerOf(await yt.actions.getWatchPlaylistAuthor(source.id, token: token))),
    describe: (owner) => owner?.id ?? 'not said',
  );

  static ({String id, String name})? _owner(YT.Playlist page) => _ownerOf(page.info.author);

  static ({String id, String name})? _ownerOf(Misc.Author? author) => switch (author) {
    Misc.Author(:final id, :final name) when youtubeChannelId.hasMatch(id) && name.trim().isNotEmpty => (id: id, name: name.trim()),
    _ => null,
  };

  /// The channel [id]'s Shorts: its tab, as the playlist YouTube keeps of
  /// them ends after a hundred.
  Future<ListingPage> _shortsOf(Innertube yt, String id, CancellationToken token) async {
    final channel = await yt.getChannel(id, token: token);
    if (!channel.tab_urls.contains(ChannelTab.shorts.slug)) return const ListingPage._(videos: [], next: null);
    ListingPage listing(YT.Feed page) => ListingPage._(
      videos: [
        for (final short in page.shorts) ?_shortVideo(short),
      ],
      next: page.has_continuation ? (token) async => listing(await page.getContinuation(token: token)) : null,
      yt: page.has_continuation ? yt : null,
    );
    return listing(await channel.getTabByURL(ChannelTab.shorts.slug, token: token));
  }

  /// [page]'s videos, less what isn't one.
  static List<Video> _videos(YT.Playlist page) => [
    for (final item in page.items)
      if (item is YTNodes.PlaylistVideo || item is YTNodes.LockupView || item is YTNodes.ShortsLockupView)
        ?_videoOrNull(item),
  ];

  /// The playlist to follow [source] by.
  static String _listId(SourceRef source) => switch (source.kind) {
    // A channel's uploads are the playlist UU + the rest of its UC id.
    SourceRefKind.channel => 'UU${source.id.substring(2)}',
    _ => source.id,
  };

  /// The playlist to look at [source] by: of a channel, its videos alone.
  static String _lookedAt(SourceRef source) => switch (source.kind) {
    SourceRefKind.channel => '${ChannelTab.videos.list!}${source.id.substring(2)}',
    _ => source.id,
  };

  /// [_browseList]'s page, once it's sure to be a playlist's, with a title.
  Future<YT.Playlist> _playlistHead(Innertube yt, String id, CancellationToken token) async {
    final page = await _browseList(yt, id, token);
    _validPlaylist(page);
    if ((page.info.title ?? '').trim().isEmpty) throw StateError('YouTube playlist missing title');
    return page;
  }

  /// Lists the videos YouTube marks unavailable rather than hide them: a
  /// video missing from the listing is gone from the playlist.
  static const _withUnavailable = 'wgYCCAA=';

  /// The first page, in the playlist's own order, but newest first where
  /// that's Popular: a podcast's episodes go by when they came out, and views
  /// would reorder them at every refresh.
  Future<YT.Playlist> _browseList(Innertube yt, String id, CancellationToken token, {InnerTubeClient? client}) async {
    Future<YT.Playlist> browse(String params) async {
      final response = await yt.actions.execute('/browse', {'browseId': 'VL$id', 'params': params, 'client': ?client?.name}, token: token);
      return YT.Playlist.create(yt.actions, response, token: token);
    }

    final page = await browse(_withUnavailable);
    // By the names YouTube gives them in English, the session's language.
    if (!page.sort_filters.any((f) => f.is_selected && f.title == 'Popular')) return page;
    final latest = page.sort_filters.where((f) => f.title == 'Latest').firstOrNull?.params;
    if (latest == null) {
      _log.warning('Playlist $id is sorted by Popular and offers no Latest');
      return page;
    }
    return browse(_bothParams(_withUnavailable, latest));
  }

  /// Browse parameters that ask for what [a] and [b] do: they're protobuf
  /// messages in base64, percent-encoded or not, and two of those end to end
  /// are one with the fields of both.
  static String _bothParams(String a, String b) =>
    base64.encode([for (final params in [a, b]) ...base64.decode(base64.normalize(Uri.decodeComponent(params)))]);

  Future<Snapshot> _playlistSnapshot(
    String id,
    CancellationToken token,
    int? pages,
    bool Function(List<Video> read)? enough,
  ) => _recover(token, (yt) async {
    var page = await _playlistHead(yt, id, token);
    final title = page.info.title ?? '';
    final artwork = _thumbnail(page.info.thumbnails);
    final owner = _owner(page);
    final videos = <Video>[];
    final seen = <String>{};
    var canRemove = true;
    final unread = <String>{};
    var repeated = 0;
    for (var read = 1; ; read++) {
      if (read > _maximumPlaylistPages) throw StateError('YouTube playlist exceeds the scan limit');
      _validPlaylist(page);
      if (page.page.alerts.isNotEmpty) canRemove = false;
      final before = videos.length;
      for (final item in page.items) {
        // YouTube's word in place of videos, as when it says an emptied
        // playlist has none: no video, nor sure enough to take one away for.
        if (item.type == 'Message') {
          canRemove = false;
          continue;
        }
        final Video video;
        try {
          video = _playlistVideo(item);
        } on UnreadItem catch (e) {
          // The rest of the listing is good, but this one may be a video the
          // show has: nothing missing is gone.
          unread.add(e.kind);
          canRemove = false;
          continue;
        }
        if (seen.add(video.id)) videos.add(video);
      }
      repeated = videos.length == before ? repeated + 1 : 0;
      if (repeated == _repeatedPages) throw StateError('YouTube repeats the pages of this playlist');
      if (!page.has_continuation) break;
      if (pages != null && read >= pages || (enough?.call(videos) ?? false)) {
        // Not the whole listing: nothing missing from it is gone.
        canRemove = false;
        break;
      }
      page = await page.getContinuation(token: token);
    }
    if (unread.isNotEmpty) {
      final error = UnreadItem((unread.toList()..sort()).join(', '));
      // Not one video: an empty show would say the playlist is.
      if (videos.isEmpty) throw error;
      _log.warning('Left items out of a playlist', error, StackTrace.current);
    }
    return Snapshot(title: title, artworkUrl: artwork, owner: owner, videos: videos, canRemove: canRemove);
  });

  /// The video's metadata and audio stream, or the reason it can't be had
  /// (private, removed, live). Throws [RateLimited] once YouTube throttles.
  Future<(Media?, String?)> media(String id, {required bool channel, required CancellationToken token}) async {
    final (:info, :reason, yt: _, client: _, at: _) = await _playerInfo(id, InnerTubeClient.WEB, token);
    if (reason != null) return (null, reason);
    final metadata = info!;
    if (_liveOf(metadata) != null) return (null, _liveReason);
    if (metadata.basic_info.is_post_live_dvr == true) return (null, processingReason);

    (YT.VideoInfo, Misc.Format) audible(_Answer answer) {
      if (answer.reason case final reason?) throw StateError('YouTube playback failed for $id: $reason');
      return (answer.info!, _preferredAudio(_formats(answer.info!)) ?? (throw StateError('YouTube returned no downloadable audio for $id')));
    }
    var asked = _playbackClient;
    var answer = await _playerInfo(id, asked, token);
    if (_unplayableAlternative[answer.client] case final alternative? when answer.reason != null) {
      asked = alternative;
      answer = await _playerInfo(id, asked, token);
    }
    var (playback, audio) = audible(answer);
    MediaStream stream;
    try {
      stream = await _stream(answer, audio, token);
    } on StateError catch (e) {
      if (e.message != 'YouTube runtime closed' || _current(answer.yt)) rethrow;
      answer = await _playerInfo(id, asked, token);
      (playback, audio) = audible(answer);
      stream = await _stream(answer, audio, token);
    }
    final contentType = _contentType(audio);
    final title = metadata.basic_info.title?.trim() ?? '';
    return (
      Media._(
        id: id,
        title: title.isEmpty ? id : title,
        description: metadata.basic_info.short_description ?? '',
        publishedAt: _publication(metadata, channel: channel),
        durationSeconds: _seconds(metadata.basic_info.duration),
        contentType: contentType,
        audio: stream,
        yt: answer.yt,
        playback: playback,
        client: answer.client,
        fallback: [if (answer.client != InnerTubeClient.TV) InnerTubeClient.TV],
      ),
      null,
    );
  }

  /// The video's audio stream, to play it now, or the reason it can't be
  /// had, as [media] gives it. One player response when all is well: what
  /// the website says of the video ([details]) can wait until it plays. None
  /// for a video played within [_playbackFor], unless its stream has to be
  /// [fresh], as the media server refused that one, or [fallback] asks for
  /// the alternative client directly after the primary client's media was
  /// refused.
  Future<(Playback?, String?)> playback(String id, CancellationToken token, {bool fresh = false, bool fallback = false}) async {
    _playbacks.removeWhere((_, kept) => DateTime.now().difference(kept.at) > _playbackFor);
    if (fresh || fallback) {
      _playbacks.remove(id);
      _recentPlaybackInfo.remove(id);
    }
    if (_playbacks[id] case final kept?) return (kept.playback, null);
    final gen = _generation;
    final (playback, reason) = await _findPlayback(id, token, fresh: fresh, fallback: fallback);
    // Without a length, the first request is one nothing renews; a live
    // stream's segments renew as any range does (StreamServer).
    if (playback != null && (playback.audio.format.content_length != null || playback.audio.segmented) && _generation == gen) {
      _playbacks[id] = (at: DateTime.now(), playback: playback);
    }
    return (playback, reason);
  }

  final _playbacks = <String, ({DateTime at, Playback playback})>{};
  final _playbackInfos = <String, ({Future<_Answer> future, CancellationToken token, Set<Object> waiters})>{};
  final _recentPlaybackInfo = <String, _Answer>{};

  /// YouTube's links last six hours, and from one address.
  static const _playbackFor = Duration(hours: 1);
  static const _recentPlaybackFor = Duration(seconds: 30);

  /// Shares one [_playbackClient] player request across concurrent callers
  /// (typically [playback] and [captions] when an episode opens), and reuses
  /// its response briefly so whichever finishes first feeds the other without
  /// asking YouTube twice.
  Future<_Answer> _playbackClientInfo(String id, CancellationToken token, {bool fresh = false}) async {
    token.throwIfCancelled();
    _recentPlaybackInfo.removeWhere((_, kept) => DateTime.now().difference(kept.at) > _recentPlaybackFor);
    if (fresh) {
      _recentPlaybackInfo.remove(id);
      return _playerInfo(id, _playbackClient, token);
    }
    if (_recentPlaybackInfo[id] case final kept? when _current(kept.yt)) return kept;
    var entry = _playbackInfos[id];
    if (entry == null) {
      final gen = _generation;
      final shared = CancellationToken();
      final waiters = <Object>{};
      late final Future<_Answer> future;
      future = _playerInfo(id, _playbackClient, shared).then((answer) {
        if (answer.info != null && answer.reason == null && _generation == gen) _recentPlaybackInfo[id] = answer;
        return answer;
      }).whenComplete(() {
        if (_playbackInfos[id]?.future == future) _playbackInfos.remove(id);
      });
      future.ignore();
      entry = (future: future, token: shared, waiters: waiters);
      _playbackInfos[id] = entry;
    }
    final waiter = Object();
    entry.waiters.add(waiter);
    final current = entry;
    try {
      return await current.future.asCancellable(token);
    } finally {
      current.waiters.remove(waiter);
      if (current.waiters.isEmpty) current.token.cancel();
    }
  }

  Future<(Playback?, String?)> _findPlayback(String id, CancellationToken token, {bool fresh = false, bool fallback = false, bool retry = true}) async {
    var answer = fallback
      ? await _playerInfo(id, _unplayableAlternative[_playbackClient] ?? _playbackClient, token)
      : await _playbackClientInfo(id, token, fresh: fresh);
    if (answer.reason == _liveReason || _liveOf(answer.info) != null) return (null, _liveReason);
    if (answer.reason != null) {
      // Out of this client's reach, or everyone's: the website says which.
      final unavailable = (await _playerInfo(id, InnerTubeClient.WEB, token)).reason;
      if (unavailable != null) return (null, unavailable);
      if (_unplayableAlternative[answer.client] case final alternative?) answer = await _playerInfo(id, alternative, token);
      if (answer.reason case final reason?) throw StateError('YouTube playback failed for $id: $reason');
    }
    final info = answer.info!;
    final audio = _preferredAudio(_formats(info));
    if (audio == null) throw StateError('YouTube returned no downloadable audio for $id');
    try {
      return (
        Playback._(
          answer.yt,
          id,
          await _stream(answer, audio, token),
          _contentType(audio),
          _pictures(_formats(info)),
          info.cpn,
          answer.client,
          captions: info.captions?.caption_tracks ?? const [],
          spoken: _spoken(info),
          description: info.basic_info.short_description ?? '',
          publishedAt: _published(info, channel: false),
        ),
        null,
      );
    } on StateError catch (e) {
      if (!retry || e.message != 'YouTube runtime closed' || _current(answer.yt)) rethrow;
      return _findPlayback(id, token, fresh: true, fallback: fallback, retry: false);
    }
  }

  /// The stream of [format], one of [playback]'s pictures.
  Future<PictureStream> picture(Playback playback, PictureFormat format, CancellationToken token) async {
    if (_current(playback._yt)) {
      try {
        final (:url, :userAgent, :identity) = await _locate(playback._yt, format._format, playback._cpn, playback._client, token);
        return PictureStream(url: url, userAgent: userAgent, identity: identity, format: format._format);
      } on StateError catch (e) {
        if (e.message != 'YouTube runtime closed' || _current(playback._yt)) rethrow;
      }
    }
    final (fresh, reason) = await this.playback(playback._id, token, fresh: true, fallback: playback._client == _unplayableAlternative[_playbackClient]);
    if (fresh == null) throw reason != null ? VideoUnavailable(reason) : const MediaUnavailable();
    final same = samePicture(fresh, format);
    if (same == null) throw const MediaUnavailable();
    final (:url, :userAgent, :identity) = await _locate(fresh._yt, same._format, fresh._cpn, fresh._client, token);
    return PictureStream(url: url, userAgent: userAgent, identity: identity, format: same._format);
  }

  /// The same picture as [of], looked up afresh.
  static PictureFormat? samePicture(Playback playback, PictureFormat of) =>
    playback.pictures.where((p) => _sameRendition(p._format, of._format)).firstOrNull;

  /// What the video's page says of it; null when YouTube won't say (the
  /// video is unavailable). With [chapters], its next response comes too, in
  /// parallel, for its chapters.
  Future<VideoDetails?> details(String id, CancellationToken token, {bool chapters = true}) async {
    final (:info, :reason, yt: _, client: _, at: _) = await _playerInfo(id, InnerTubeClient.WEB, token, next: chapters);
    if (reason != null) return null;
    final title = info!.basic_info.title?.trim() ?? '';
    return (
      title: title.isEmpty ? null : title,
      description: info.basic_info.short_description ?? '',
      publishedAt: _publication(info, channel: false),
      chapters: chapters ? _chapters(info) : const <Chapter>[],
    );
  }

  /// After the media server refused [media]'s stream: another copy of the
  /// same rendition, else the same video from the next fallback client.
  /// False when there is nothing left to try.
  Future<bool> fallback(Media media, CancellationToken token) async {
    final refused = media.audio.format;
    media._refused.add(refused);
    final others = _formats(media._playback).where((f) => !media._refused.contains(f) && _sameRendition(refused, f) && _usable(f));
    if (others.firstOrNull case final format?) {
      if (_current(media._yt)) {
        try {
          final (:url, :userAgent, :identity) = await _locate(media._yt, format, media._playback.cpn, media._client, token);
          media.audio = MediaStream(url: url, userAgent: userAgent, identity: identity, format: format);
          return true;
        } on StateError catch (e) {
          if (e.message != 'YouTube runtime closed' || _current(media._yt)) rethrow;
        }
      }
      media._fallback.insert(0, media._client);
    }
    while (media._fallback.isNotEmpty) {
      final client = media._fallback.removeAt(0);
      final _Answer answer;
      try {
        answer = await _playerInfo(media.id, client, token);
      } on SignInRequired {
        continue;
      }
      final info = answer.info;
      if (answer.reason != null || info == null) continue;
      final audio = _preferredAudio(_formats(info));
      if (audio == null || _contentType(audio) != media.contentType) continue;
      media
        .._yt = answer.yt
        .._playback = info
        .._client = answer.client
        ..audio = await _stream(answer, audio, token);
      return true;
    }
    return false;
  }

  /// The video's caption tracks, and the language it's spoken in when
  /// YouTube says: those of its playback, while it's kept for playing it,
  /// else of one player request as the playback client, whose tracks
  /// YouTube serves as they are (the website's want a proof of origin).
  /// Empty when it has none or YouTube won't say. [fresh] asks again, for
  /// addresses that have expired.
  Future<({List<YT.CaptionTrackData> tracks, String? spoken})> captions(String id, CancellationToken token, {bool fresh = false}) async {
    if (_playbacks[id] case final kept? when !fresh && DateTime.now().difference(kept.at) <= _playbackFor) {
      return (tracks: kept.playback.captions, spoken: kept.playback.spoken);
    }
    final info = (await _playbackClientInfo(id, token, fresh: fresh)).info;
    return (tracks: info?.captions?.caption_tracks ?? const <YT.CaptionTrackData>[], spoken: info == null ? null : _spoken(info));
  }

  /// The language of [info]'s sound as recorded: a video dubbed in other
  /// languages has its original among its formats.
  String? _spoken(YT.VideoInfo info) =>
    _formats(info).where((f) => f.has_audio && f.is_original && (f.language?.isNotEmpty ?? false)).firstOrNull?.language;

  /// What a caption track says, as YouTube's json3: each word timed in its
  /// own speech recognition's. Its address lasts hours: one that's expired
  /// is asked for again, once. YouTube turning the network away is
  /// [CaptionsRefused].
  Future<String> captionTrack(YT.CaptionTrackData track, CancellationToken token) => traced(_log, 'captions ${track.vss_id}', () async {
    var got = await _recover(token, (yt) => yt.getCaptionTrack(track.base_url, token: token));
    final id = Uri.tryParse(track.base_url)?.queryParameters['v'];
    if (got.status != 429 && (got.status != 200 || got.text.isEmpty) && id != null) {
      final fresh = (await captions(id, token, fresh: true)).tracks.where((t) => t.vss_id == track.vss_id).firstOrNull;
      if (fresh != null) got = await _recover(token, (yt) => yt.getCaptionTrack(fresh.base_url, token: token));
    }
    if (got.status == 429) throw const CaptionsRefused();
    if (got.status != 200) throw HttpException('YouTube’s captions answered HTTP ${got.status}');
    if (got.text.isEmpty) throw const FormatException('YouTube sent no captions');
    return got.text;
  }, describe: (t) => '${t.length} characters');

  /// The video's chapters, for Cloud uploads or offline downloads: from
  /// listenjar.com in a browser (whose requests to YouTube leave from
  /// Listenjar's server and are turned away), else from YouTube with
  /// listenjar.com as fallback when YouTube refuses. Empty when it has none,
  /// null when YouTube says the video is unavailable.
  Future<List<Chapter>?> chapters(String id, CancellationToken token) async {
    Future<List<Chapter>> fromSite() =>
      traced(_log, 'chapters of $id from listenjar.com', () => siteChapters(id, token), describe: (c) => '${c.length} chapters');
    if (kIsWeb) return fromSite();
    try {
      return (await details(id, token))?.chapters;
    } on CancelledException {
      rethrow;
    } catch (e, stack) {
      if (unreachable(e)) rethrow;
      _log.fine('Chapters for $id: YouTube said nothing', e);
      try {
        return await fromSite();
      } on CancelledException {
        rethrow;
      } catch (fallbackError) {
        _log.fine('Chapters for $id from listenjar.com also failed', fallbackError);
        Error.throwWithStackTrace(e, stack);
      }
    }
  }

  /// The chapters on the player bar: the creator's, from the description,
  /// else the ones YouTube made.
  static List<Chapter> _chapters(YT.VideoInfo info) {
    final markers = info.player_overlays?.decorated_player_bar?.player_bar?.markers_map ?? const <YTNodes.Marker>[];
    final marker = markers.where((m) => m.marker_key == 'DESCRIPTION_CHAPTERS' && m.value.chapters.isNotEmpty).firstOrNull ??
      markers.where((m) => m.value.chapters.isNotEmpty).firstOrNull;
    return [
      for (final (i, c) in (marker?.value.chapters ?? const <YTNodes.Chapter>[]).indexed)
        (
          start: Duration(milliseconds: c.time_range_start_millis.round()),
          title: switch (c.title.text?.trim()) {
            final t? when t.isNotEmpty => t,
            _ => 'Chapter ${i + 1}',
          },
        ),
    ];
  }

  /// A player response, or the reason the video is unavailable (and, when
  /// YouTube answered with an error, no response). With [next], YouTube.js's
  /// `getInfo`: the next response too, in parallel, for the chapters. A
  /// video for the signed in throws unless it's wanted [anyway]. A bot check
  /// is asked again once, as a new session ([_renew]). What YouTube shows
  /// only the signed in is asked as the listener's account, if they have one.
  Future<_Answer> _playerInfo(
    String id,
    InnerTubeClient client,
    CancellationToken token, {
    bool next = false,
    bool anyway = false,
  }) async {
    Future<_Answer> asAccount() => _accountInfo(id, client, token, next: next, anyway: anyway);
    if (_checked case final at? when DateTime.now().difference(at) < _checkedFor) {
      if (await _hasAccount()) return asAccount();
    }
    final SignInRequired refusal;
    try {
      return await _anyoneInfo(id, client, token, next: next, anyway: anyway);
    } on SignInRequired catch (e) {
      refusal = e;
    }
    if (!await _hasAccount()) throw refusal;
    final answer = await asAccount();
    if (refusal.botCheck) _checked = DateTime.now();
    return answer;
  }

  /// [_playerInfo] as nobody in particular.
  Future<_Answer> _anyoneInfo(
    String id,
    InnerTubeClient client,
    CancellationToken token, {
    required bool next,
    required bool anyway,
  }) async {
    Innertube? ranOn;
    try {
      return await _playerInfoOnce(id, client, token, next: next, anyway: anyway, onRuntime: (yt) => ranOn = yt);
    } on SignInRequired catch (e) {
      // One for the signed in says nothing of the session.
      if (!e.botCheck) rethrow;
      final bool renewed;
      try {
        renewed = await _renew(token, expected: ranOn);
      } on CancelledException {
        rethrow;
      } catch (_) {
        // No new session to ask as: the check is what there is to say.
        throw e;
      }
      if (!renewed) rethrow;
      return _playerInfoOnce(id, client, token, next: next, anyway: anyway);
    }
  }

  /// [_playerInfo] as the listener's account: to play, as the TV app
  /// ([_accountPlayback]), whose second client is for what the first one
  /// can't play.
  Future<_Answer> _accountInfo(
    String id,
    InnerTubeClient client,
    CancellationToken token, {
    required bool next,
    required bool anyway,
  }) async {
    Future<_Answer> ask(InnerTubeClient client) =>
      _playerInfoOnce(id, client, token, next: next, anyway: anyway, account: true);
    if (client != _playbackClient) return ask(client);
    final [first, second] = _accountPlayback;
    try {
      final answer = await ask(first);
      if (answer.reason == null && _preferredAudio(_formats(answer.info!)) != null || answer.reason == _liveReason) return answer;
    } on SignInRequired catch (e) {
      _log.info('${first.name} was refused $id as the account', e);
    }
    return ask(second);
  }

  Future<_Answer> _playerInfoOnce(
    String id,
    InnerTubeClient client,
    CancellationToken token, {
    required bool next,
    required bool anyway,
    bool account = false,
    void Function(Innertube)? onRuntime,
  }) async {
    if (_limited case (:final reason, :final at) when DateTime.now().difference(at) < _limitedFor) throw reason;
    var ranOn = _innertube;
    Future<YT.VideoInfo> ask(Innertube yt) async {
      ranOn = yt;
      if (account && _accountPlayback.contains(client)) {
        await _ensureTvPlayer(yt, token);
      } else if (client != _playbackClient) {
        await _ensurePlayer(yt, token);
      }
      onRuntime?.call(yt);
      return traced(
        _log,
        '${next ? 'player and next' : 'player'} $id as ${client.name}${account ? ', signed in' : ''}',
        () => next ? yt.getInfo(id, client: client, token: token) : yt.getBasicInfo(id, client: client, token: token),
        describe: (info) => info.playability_status?.status ?? 'no status',
      );
    }
    _Answer answered(YT.VideoInfo? info, [String? reason]) => (yt: ranOn, client: client, info: info, reason: reason, at: DateTime.now());
    final YT.VideoInfo info;
    try {
      info = account ? await _asAccount(token, ask) : await _recover(token, ask);
    } on InnertubeError catch (e) {
      // A failed request's is its body.
      final status = switch (e.info) {
        final Map<Object?, Object?> info => YT.IPlayabilityStatus.fromJson(info) ?? YT.IPlayabilityStatus.fromJson(info['playability_status']),
        _ => null,
      };
      if (status != null && status.status == 'ERROR') return answered(null, _unavailable(status));
      rethrow;
    }
    final status = info.playability_status;
    if (status == null) throw StateError('YouTube player response missing playability status');
    switch (status.status) {
      case 'OK':
        if (info.basic_info.id != id) throw StateError('YouTube metadata video ID differs from the requested video');
        return answered(info);
      case 'UNPLAYABLE':
        return answered(info, _unavailable(status));
      case 'LIVE_STREAM_OFFLINE':
        return answered(info, anyway ? _reasonText(status) : _liveReason);
      // Not a bot check, which says nothing of the video.
      case 'LOGIN_REQUIRED' when anyway && !_botCheck.hasMatch(status.reason) || status.reason == 'Private video':
        return answered(info, _reasonText(status));
      case 'LOGIN_REQUIRED':
        // Asked to sign in though it has: maybe it no longer is.
        if (account) unawaited(_doubt());
        throw SignInRequired('${status.reason} ($id)', signedIn: account);
      case final other:
        throw StateError('YouTube could not resolve $id ($other): ${status.reason}');
    }
  }

  /// A skip reason, except a rate limit, which says nothing about the video
  /// and stops the whole session.
  String _unavailable(YT.IPlayabilityStatus status) {
    final reason = _reasonText(status);
    if (!reason.replaceAll('’', "'").contains(_rateLimitNotice)) return reason;
    final limited = RateLimited(reason);
    _limited = (reason: limited, at: DateTime.now());
    throw limited;
  }

  /// The stream of [format], which [answer] has, once the media servers open
  /// it.
  Future<MediaStream> _stream(_Answer answer, Misc.Format format, CancellationToken token) async {
    final info = answer.info!;
    final (:url, :userAgent, :identity) = await _locate(answer.yt, format, info.cpn, answer.client, token);
    if (info.preroll_ads_ms > 0) {
      await traced(_log, 'wait out ads', () => _waitForAds(url, userAgent, answer.at.add(Duration(milliseconds: info.preroll_ads_ms)), token));
    }
    return MediaStream(url: url, userAgent: userAgent, identity: identity, format: format);
  }

  /// Waits for the media servers to open [url]. An account without Premium
  /// has ads before the video, and they refuse its streams until those would
  /// be [over], or a few seconds less: from then on the first byte is asked
  /// for until it comes. Never waits longer than [_adsAtMost]; what's refused
  /// after that is the downloader's to say.
  Future<void> _waitForAds(Uri url, String userAgent, DateTime over, CancellationToken token) async {
    final until = DateTime.now().add(_adsAtMost);
    Future<void> sleep(Duration time) => time > Duration.zero ? Future<void>.delayed(time).asCancellable(token) : Future.value();
    Duration left(DateTime at) => at.difference(DateTime.now());
    await sleep(left(over.isBefore(until) ? over : until) - const Duration(seconds: 4));
    while (left(until) > Duration.zero) {
      int? status;
      try {
        status = (await _fetch(FetchRequest(url: '$url', method: 'GET', headers: [('User-Agent', userAgent), ('Range', 'bytes=0-0')]), token)).status;
      } on CancelledException {
        rethrow;
      } catch (e) {
        _log.fine('No answer while the ads last', e);
      }
      switch (status) {
        case 200 || 206: return;
        case null || 403: await sleep(const Duration(milliseconds: 250));
        // Not what a stream held back says: it waits to the end of them.
        case _: return sleep(left(over.isBefore(until) ? over : until));
      }
    }
  }

  static const _adsAtMost = Duration(seconds: 45);

  Future<({Uri url, String userAgent, String identity})> _locate(
    Innertube yt,
    Misc.Format format,
    String cpn,
    InnerTubeClient client,
    CancellationToken token,
  ) => _recover(token, runtime: yt, retry: false, (yt) async {
    final tv = _accountPlayback.contains(client) && identical(yt, _signedIn?.yt);
    if (tv) {
      await _ensureTvPlayer(yt, token);
    } else if (_scrambled(format)) {
      await _ensurePlayer(yt, token);
    }
    final player = tv ? yt.session.tv_player : yt.session.player;
    final resolved = Uri.parse(
      await traced(_log, 'decipher itag ${format.itag}', () => format.decipher(player, token: token)),
    );
    final url = resolved.replace(queryParameters: {...resolved.queryParametersAll, 'cpn': cpn});
    // The media servers expect the user agent of the client that asked.
    final agent = switch (client) {
      InnerTubeClient.VISIONOS || InnerTubeClient.TV || InnerTubeClient.TV_DOWNGRADED => Constants.CLIENTS[client.name]!['USER_AGENT']! as String,
      _ => yt.session.user_agent ?? '',
    };
    final length = format.content_length;
    final identity = [
      format.itag,
      format.mime_type,
      length?.toString() ?? 'None',
      ?url.queryParameters['xtags'],
    ].join(':');
    return (url: url, userAgent: agent, identity: identity);
  });
}

/// What listenjar.com reads of the YouTube video [id]'s chapters, as its
/// page shows them (apps/web's chapters.json): YouTube answers it on the edge.
Future<List<Chapter>> siteChapters(String id, CancellationToken token) async {
  token.throwIfCancelled();
  final client = http.Client();
  final cancel = CancellableCompleter<void>(token, onCancel: client.close);
  cancel.future.ignore();
  try {
    final response = await client
      .get(currentConfig().web.resolve('/podcasts/youtube/video/${Uri.encodeComponent(id)}/chapters.json'))
      .timeout(const Duration(seconds: 15))
      .asCancellable(token);
    if (response.statusCode != 200) throw TransferStatusException('listenjar.com chapters for $id', response.statusCode);
    return switch (jsonDecode(response.body)) {
      {'chapters': final List<Object?> list} => [
        for (final c in list)
          if (c case {'start': final num start, 'title': final String title}) (start: Duration(milliseconds: (start * 1000).round()), title: title),
      ],
      _ => throw FormatException('listenjar.com sent no chapters for $id'),
    };
  } finally {
    if (!cancel.isCompleted) cancel.complete();
    client.close();
  }
}

/// A source as the engine reads it: a video id, a playlist id, or a channel's
/// `UC…` id (or, before it is resolved, its link).
enum SourceRefKind { video, playlist, channel }

final class SourceRef {
  const SourceRef(this.kind, this.id, this.url);
  final SourceRefKind kind;
  final String id;
  final String url;

  /// A feed's canonical source URL (public.yaml `Source.url`), or null.
  static SourceRef? parse(String kind, String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    return switch (kind) {
      'video' when _videoId.hasMatch(uri.queryParameters['v'] ?? '') =>
        SourceRef(SourceRefKind.video, uri.queryParameters['v']!, url),
      'playlist' when (uri.queryParameters['list'] ?? '').isNotEmpty =>
        SourceRef(SourceRefKind.playlist, uri.queryParameters['list']!, url),
      'channel' => SourceRef(SourceRefKind.channel, uri.pathSegments.lastOrNull ?? '', url),
      _ => null,
    };
  }
}

final _videoId = RegExp(r'^[\w-]{11}$');
final _views = RegExp(r'^\d[\d.,]*\s?[KMB]?( (views?|watching|waiting))?$');
final _length = RegExp(r'^\d+(:\d\d){1,2}$');
final _upcomingBadge = RegExp(r'^(UPCOMING|PREMIERES)', caseSensitive: false);
final _liveBadge = RegExp(r'^(LIVE|PREMIERE)', caseSensitive: false);

/// What a lockup's badges say of a stream. A station is a live stream that
/// never ends.
LiveState? _liveBadged(String contentType, List<String> badges) {
  if (badges.any(_upcomingBadge.hasMatch)) return LiveState.upcoming;
  return contentType == 'STATION' || badges.any(_liveBadge.hasMatch) ? LiveState.live : null;
}

String? _channelId(String? id) => id != null && youtubeChannelId.hasMatch(id) ? id : null;

/// A playlist YouTube would keep of a channel's, had it any such video.
bool _noSuchList(InnertubeError e) => e.message.contains('playlist does not exist');

/// A Short as a listing has it: its title, and no more.
Video? _shortVideo(YTNodes.ShortsLockupView short) => switch (_shortId(short)) {
  final id? => Video(id: id, title: _titled(short.overlay_metadata.primary_text?.toString())),
  null => null,
};

String? _shortId(YTNodes.ShortsLockupView short) {
  final id = switch (short.on_tap_endpoint?.payload) {
    {'videoId': final String id} => id,
    _ => short.entity_id.replaceFirst('shorts-shelf-item-', ''),
  };
  return _videoId.hasMatch(id) ? id : null;
}

String? _titled(String? title) {
  final trimmed = title?.trim() ?? '';
  return trimmed.isEmpty ? null : trimmed;
}

/// The channel a video's lockup names first.
({String id, String name})? _lockupChannel(YTNodes.LockupView lockup) {
  for (final row in lockup.metadata?.metadata?.metadata_rows ?? const <YTNodes.MetadataRow>[]) {
    for (final part in row.metadata_parts ?? const <YTNodes.MetadataPart>[]) {
      for (final text in [part.text, part.avatar_stack?.text]) {
        if (text?.endpoint?.payload case {'browseId': final String id} when youtubeChannelId.hasMatch(id)) {
          return (id: id, name: text!.toString().trim());
        }
      }
    }
  }
  return null;
}
final youtubeChannelId = RegExp(r'^UC[\w-]{22}$');
final _channelUrl = RegExp(r'^https://www\.youtube\.com/channel/(UC[\w-]{22})$');

/// What a lockup's or video's thumbnail badges say (`1:02:03`, `15 videos`,
/// `LIVE`).
List<String> _badges(YTNodes.YTNode? image) => [
  if (image case YTNodes.ThumbnailView(:final overlays))
    for (final overlay in overlays)
      ...switch (overlay) {
        YTNodes.ThumbnailOverlayBadgeView(:final badges) || YTNodes.ThumbnailBottomOverlayView(:final badges) =>
          badges.map((b) => b.text).where((t) => t.isNotEmpty),
        _ => const <String>[],
      },
];

/// The parts of a lockup's metadata rows; a video's byline can sit on an
/// avatar stack instead of in the text.
List<List<String>> _metadataRows(YTNodes.LockupView lockup) => [
  for (final row in lockup.metadata?.metadata?.metadata_rows ?? const <YTNodes.MetadataRow>[])
    [
      for (final part in row.metadata_parts ?? const <YTNodes.MetadataPart>[])
        switch ((part.text?.toString(), part.avatar_stack?.text?.toString())) {
          (final text?, _) when text.isNotEmpty => text,
          (_, final stack?) when stack.isNotEmpty => stack,
          _ => '',
        },
    ],
];

/// How many watched, watch a live video, or wait for one: `69M` is of views.
String _spokenViews(String views) => views.contains(' ') ? views : '$views views';

SearchResult? _searchResult(YTNodes.YTNode node) {
  String? clean(String? text) => text == null || text.trim().isEmpty ? null : text.trim();
  switch (node) {
    case YTNodes.Video(:final video_id, :final is_live, :final is_upcoming) when _videoId.hasMatch(video_id):
      final title = node.title.toString().trim();
      if (title.isEmpty) return null;
      final views = clean(node.short_view_count?.toString());
      return SearchResult(
        kind: SourceRefKind.video,
        id: video_id,
        url: 'https://www.youtube.com/watch?v=$video_id',
        title: title,
        details: [?clean(node.author?.name), if (views != null) _spokenViews(views)],
        thumbnailUrl: _thumbnail(node.thumbnails),
        badge: clean(node.duration?.text),
        published: listedAge(node.published?.toString() ?? ''),
        channelId: _channelId(node.author?.id),
        live: is_upcoming == true ? LiveState.upcoming : is_live ? LiveState.live : null,
      );
    case YTNodes.Channel(:final id) when youtubeChannelId.hasMatch(id):
      final title = node.author?.name.trim() ?? '';
      if (title.isEmpty) return null;
      final texts = [node.subscriber_count?.toString() ?? '', node.video_count?.toString() ?? ''].map((t) => t.trim());
      return SearchResult(
        kind: SourceRefKind.channel,
        id: id,
        url: 'https://www.youtube.com/channel/$id',
        title: title,
        details: [
          ...texts.where((t) => t.startsWith('@')),
          ...texts.where((t) => t.contains('subscriber')),
        ],
        thumbnailUrl: _thumbnail(node.author?.thumbnails ?? const []),
      );
    // A channel's releases, among others.
    case YTNodes.Playlist(:final id, :final thumbnails) when id.isNotEmpty && !id.startsWith('RD'):
      final title = node.title.toString().trim();
      if (title.isEmpty) return null;
      return SearchResult(
        kind: SourceRefKind.playlist,
        id: id,
        url: 'https://www.youtube.com/playlist?list=$id',
        title: title,
        details: const [],
        thumbnailUrl: _thumbnail(thumbnails),
        badge: clean(node.video_count?.toString()),
      );
    // YouTube now lists most videos and channels as lockups: the details
    // sit in rows of parts and the length in a thumbnail badge.
    case YTNodes.LockupView(:final content_type, content_id: final id?, :final content_image):
      final title = node.metadata?.title?.toString().trim() ?? '';
      if (title.isEmpty) return null;
      // A channel's lockup shows an avatar where others show a thumbnail.
      final image = switch (content_image) {
        YTNodes.CollectionThumbnailView(:final primary_thumbnail) => primary_thumbnail,
        _ => content_image,
      };
      final thumbnails = switch ((image, content_image)) {
        (YTNodes.ThumbnailView(image: final thumbnails), _) => thumbnails,
        (_, YTNodes.DecoratedAvatarView(:final avatar?)) => avatar.image,
        _ => const <Misc.Thumbnail>[],
      };
      final badges = _badges(image);
      final rows = _metadataRows(node);
      final parts = [for (final part in rows.firstOrNull ?? const <String>[]) ?clean(part)];
      switch (content_type) {
        case 'VIDEO' || 'STATION' when _videoId.hasMatch(id):
          final views = parts.where(_views.hasMatch).firstOrNull;
          return SearchResult(
            kind: SourceRefKind.video,
            id: id,
            url: 'https://www.youtube.com/watch?v=$id',
            title: title,
            details: [
              ?parts.where((p) => !_views.hasMatch(p) && !p.contains('ago')).firstOrNull,
              if (views != null) _spokenViews(views),
            ],
            thumbnailUrl: _thumbnail(thumbnails),
            badge: badges.where(_length.hasMatch).firstOrNull,
            // A row of its own, under the channel's.
            published: rows.expand((r) => r).map(listedAge).nonNulls.firstOrNull,
            channelId: _lockupChannel(node)?.id,
            live: _liveBadged(content_type, badges),
          );
        case 'CHANNEL' when youtubeChannelId.hasMatch(id):
          return SearchResult(
            kind: SourceRefKind.channel,
            id: id,
            url: 'https://www.youtube.com/channel/$id',
            title: title,
            details: [...parts.where((p) => p.startsWith('@')), ...parts.where((p) => p.contains('subscriber'))],
            thumbnailUrl: _thumbnail(thumbnails),
          );
        // A podcast is a playlist its channel calls one. Mixes (RD…) are made
        // up per listener and never end.
        // Paid shows (SHOW) aren't playlists.
        case 'PLAYLIST' || 'PODCAST' || 'COURSE' || 'ALBUM' when id.isNotEmpty && !id.startsWith('RD'):
          return SearchResult(
            kind: SourceRefKind.playlist,
            id: id,
            url: 'https://www.youtube.com/playlist?list=$id',
            title: title,
            details: [
              // Whose it is, or when it changed; not the link to all of it.
              ?clean(rows.expand((r) => r).where((p) => !p.startsWith('View full ')).firstOrNull),
            ],
            thumbnailUrl: _thumbnail(thumbnails),
            badge: badges.where((b) => b.contains(RegExp(r'\d'))).firstOrNull,
            podcast: content_type == 'PODCAST',
          );
      }
      return null;
    default:
      return null;
  }
}

bool _allowedHost(Uri url) {
  if (url.scheme != 'https') return false;
  return const ['youtube.com', 'google.com', 'googleapis.com', 'googlevideo.com', 'ytimg.com']
    .any((base) => url.host == base || url.host.endsWith('.$base'));
}

void _validPlaylist(YT.Playlist page) {
  if (!page.is_complete) throw StateError('YouTube playlist could not be parsed completely; no changes were made');
  for (final alert in page.page.alerts) {
    final type = switch (alert) {
      YTNodes.Alert(:final alert_type) || YTNodes.AlertWithButton(:final alert_type) => alert_type,
      _ => null,
    };
    if (type != 'INFO' && type != 'WARNING') throw StateError('YouTube could not list this playlist');
  }
}

/// An item of a playlist that is no video this app can read, by its [kind]:
/// what YouTube.js calls it, and its content type.
final class UnreadItem implements Exception {
  const UnreadItem(this.kind);
  final String kind;
  @override
  String toString() => 'YouTube listed something Listenjar can’t read yet: $kind';
}

/// The video [item] is, or null when it's none.
Video? _videoOrNull(YTNodes.YTNode item) {
  try {
    return _playlistVideo(item);
  } on UnreadItem {
    return null;
  }
}

Video _playlistVideo(YTNodes.YTNode item) {
  switch (item) {
    case YTNodes.PlaylistVideo(:final id, :final title, :final duration, :final author, :final is_live, :final is_upcoming, :final is_playable)
        when _videoId.hasMatch(id):
      final channelId = _channelId(author?.id);
      return Video(
        id: id,
        // A private or deleted one is `[Private video]`, and won't play.
        title: is_playable ? _titled(title.toString()) : null,
        durationSeconds: _seconds(duration.seconds),
        channelId: channelId,
        channel: channelId == null ? null : author!.name.trim(),
        live: is_upcoming ? LiveState.upcoming : is_live ? LiveState.live : null,
        published: item.video_info?.text?.split(RegExp(r'[•·]')).map(listedAge).nonNulls.firstOrNull,
      );
    case YTNodes.LockupView(content_id: final id?, :final content_type, :final metadata, :final content_image) when _videoId.hasMatch(id):
      if (!const {'VIDEO', 'SHORT', 'STATION'}.contains(content_type)) throw UnreadItem('LockupView $content_type');
      final badges = _badges(content_image);
      final channel = _lockupChannel(item);
      return Video(
        id: id,
        title: _titled(metadata?.title?.toString()),
        durationSeconds: badges.map(_badgeSeconds).nonNulls.firstOrNull,
        channelId: channel?.id,
        channel: channel?.name,
        live: _liveBadged(content_type, badges),
        published: _metadataRows(item).expand((row) => row).map(listedAge).nonNulls.firstOrNull,
      );
    // In a playlist of Shorts alone, which YouTube shows as a grid of them,
    // with no more than their titles.
    case YTNodes.ShortsLockupView():
      return _shortVideo(item) ?? (throw const UnreadItem('ShortsLockupView with an odd id'));
    default:
      throw UnreadItem(switch (item) {
        YTNodes.LockupView(:final content_type, :final content_id) => 'LockupView $content_type ${content_id == null ? 'without an id' : 'with an odd id'}',
        YTNodes.PlaylistVideo() => 'PlaylistVideo with an odd id',
        _ => item.type,
      });
  }
}

/// `1:02:03` or `4:05` as seconds.
int? _badgeSeconds(String value) {
  final parts = value.split(':');
  if (parts.length < 2 || parts.length > 3) return null;
  var total = 0;
  for (final part in parts) {
    final n = int.tryParse(part);
    if (n == null || n < 0) return null;
    total = total * 60 + n;
  }
  return total > 0 ? total : null;
}

int? _seconds(num? value) {
  if (value == null || value.isNaN || value.isInfinite || value <= 0) return null;
  return value.ceil();
}

/// The reason YouTube gave, with the detail its error screen adds.
String _reasonText(YT.IPlayabilityStatus status) {
  final reason = status.reason.trim();
  final detail = switch (status.error_screen) {
    YTNodes.PlayerErrorMessage(:final subreason, :final reason) => (subreason.text ?? reason.text ?? '').trim(),
    _ => '',
  };
  if (detail.isNotEmpty && detail != reason) return reason.isEmpty ? detail : '$reason: $detail';
  return reason.isEmpty ? 'YouTube playback unavailable' : reason;
}

/// `1:02:03`, `4:05`, as search shows a video's length.
String _clock(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = (seconds % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}

/// `950`, `12K`, `1.2M`, `3B`, as search shows a count of views.
String _compact(int n) {
  for (final (size, suffix) in const [(1000000000, 'B'), (1000000, 'M'), (1000, 'K')]) {
    if (n >= size) {
      final v = n / size;
      return '${v >= 10 ? v.floor() : (v * 10).floor() / 10}$suffix'.replaceFirst('.0$suffix', suffix);
    }
  }
  return '$n';
}

/// The largest thumbnail, as an https URL.
String? _thumbnail(List<Misc.Thumbnail> thumbnails) {
  Misc.Thumbnail? best;
  for (final t in thumbnails) {
    if (best == null || t.width * t.height >= best.width * best.height) best = t;
  }
  final url = best?.url;
  if (url == null || url.isEmpty) return null;
  final absolute = url.startsWith('//') ? 'https:$url' : url;
  // Podcast apps take JPEG or PNG artwork, not WebP; YouTube serves every
  // video thumbnail as JPEG too.
  if (_webpThumbnail.firstMatch(absolute) case final m?) return 'https://i.ytimg.com/vi/${m[1]}/${m[2]}.jpg';
  return absolute;
}

final _webpThumbnail = RegExp(r'^https://i\.ytimg\.com/vi_webp/([A-Za-z0-9_-]{11})/(\w+)\.webp(?:\?.*)?$');

/// When the video came out: its upload date for a channel, its publish date
/// otherwise, whichever there is.
DateTime _publication(YT.VideoInfo info, {required bool channel}) => _published(info, channel: channel) ?? DateTime.now().toUtc();

DateTime? _published(YT.VideoInfo info, {required bool channel}) {
  final microformat = info.page.firstOrNull?.microformat;
  final (publish, upload) = microformat is YTNodes.PlayerMicroformat ? (microformat.publish_date, microformat.upload_date) : ('', '');
  final (first, second) = channel ? (upload, publish) : (publish, upload);
  final date = first.isNotEmpty ? first : second;
  return DateTime.tryParse(date)?.toUtc();
}

/// Every stream the player response lists.
List<Misc.Format> _formats(YT.VideoInfo info) => [...?info.streaming_data?.formats, ...?info.streaming_data?.adaptive_formats];

bool _usable(Misc.Format f) =>
  f.drm_families.isEmpty && !f.is_type_otf && [f.url, f.cipher, f.signature_cipher].any((s) => s != null && s.isNotEmpty);

/// Whether only the JavaScript player can tell [f]'s URL.
bool _scrambled(Misc.Format f) => switch (f.url) {
  null || '' => true,
  final url => Uri.parse(url).queryParameters.containsKey('n'),
};

bool _isAAC(Misc.Format f) => f.mime_type.contains('mp4a.40.');

/// The default audio track's best audio-only format, AAC before Opus.
Misc.Format? _preferredAudio(List<Misc.Format> formats) {
  Misc.Format? audio;
  for (final f in formats) {
    if (!_usable(f) || !f.has_audio || f.has_video || (f.audio_track != null && !f.audio_track!.audio_is_default)) continue;
    if (!_isAAC(f) && !f.mime_type.startsWith('audio/webm')) continue;
    if (audio == null ||
      (_isAAC(f) && !_isAAC(audio)) ||
      (_isAAC(f) == _isAAC(audio) && f.bitrate > audio.bitrate)) {
      audio = f;
    }
  }
  return audio;
}

/// The pictures this app plays: without sound in them, a size known, and not
/// HDR, which would need the display's help. The sharpest first, and of one
/// size the one that takes fewest bytes last.
List<PictureFormat> _pictures(List<Misc.Format> formats) {
  final pictures = [
    for (final f in formats)
      if (_usable(f) && f.has_video && !f.has_audio && (f.width ?? 0) > 0 && (f.height ?? 0) > 0)
        if (_pictureCodec(f.mime_type) case final codec?) PictureFormat._(codec, f),
  ];
  pictures.sort((a, b) => switch (b.height.compareTo(a.height)) {
    0 => b.bitrate.compareTo(a.bitrate),
    final c => c,
  });
  return pictures;
}

final _pictureMime = RegExp(r'^video/(mp4|webm); codecs="(avc1|vp9|vp09\.00|av01\.0\.\w+\.08)');

PictureCodec? _pictureCodec(String mime) {
  final m = _pictureMime.firstMatch(mime);
  // VP9's second profile is HDR.
  if (m == null || mime.contains('vp9.2')) return null;
  return switch (m[2]!) {
    'avc1' => PictureCodec.h264,
    'vp9' || 'vp09.00' => PictureCodec.vp9,
    _ => PictureCodec.av1,
  };
}

String _contentType(Misc.Format f) => _isAAC(f) ? 'audio/mp4' : 'audio/webm';

bool _sameRendition(Misc.Format a, Misc.Format b) {
  if (a.itag != b.itag || a.mime_type != b.mime_type) return false;
  if (a.audio_track == null || b.audio_track == null) return a.audio_track == null && b.audio_track == null;
  return a.audio_track!.id == b.audio_track!.id;
}
