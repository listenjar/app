// Following shows and keeping them fresh: opens a feed from search or a
// pasted link, follows and unfollows, refreshes every followed feed (four
// at a time, about hourly and at launch, see schedule.dart), downloads new
// episodes of shows set to and tells the listener of those they asked to hear
// of (notifications.dart), keeps YouTube videos as shows of one episode,
// imports and exports OPML, and follows the signed-in listener's own
// Listenjar feeds, so they play here like any podcast. The library
// (library.dart) holds the results. No widgets here.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

import 'backend/api.dart' show SourceKind;
import 'artwork.dart';
import 'config.dart';
import 'directory.dart';
import 'downloads.dart';
import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'net.dart';
import 'notifications.dart' show tellOfNew;
import 'rss.dart';
import 'signin.dart' show apiClient;
import 'slots.dart';
import 'youtube.dart';

final _log = Logger('podcasts');

/// How many shows refresh at once, but for one the listener asks for itself.
/// Thirty at once time out together on a slow connection, and leave none of it
/// to the episodes on their way to the RSS feeds.
const _refreshWorkers = 4;

/// How many shows list their whole back catalogue at once. On a new phone every
/// show in the listener's Cloud does, thousands of videos each, and the newest
/// episodes on their way to the RSS feeds would wait for all of them.
const _catalogueReads = 2;

/// A refresh this recent is fresh enough for a launch or a resume.
const _fresh = Duration(minutes: 15);

/// Podcast apps' own link schemes for a feed, and a bare address, made into
/// the feed's URL the way AntennaPod's `UrlChecker.prepareUrl` does: the
/// address as given, `http://` when it names no scheme. Also Apple's
/// `podcast://`. Null when [input] isn't a link at all.
Uri? feedUrl(String input) {
  final text = _prepare(input.trim());
  if (text.contains(' ')) return null;
  final uri = Uri.tryParse(text);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) return null;
  if (!_host.hasMatch(uri.host) && !_ipv4.hasMatch(uri.host) && uri.host != 'localhost') return null;
  return uri;
}

/// A name ending in a top-level domain: two letters or more, or an
/// internationalized one, so words like `f.e.a.r` or `1.5` stay a search.
final _host = RegExp(r'^[\w-]+(\.[\w-]+)*\.([a-z]{2,}|xn--[a-z0-9-]+)$', caseSensitive: false);
final _ipv4 = RegExp(r'^\d{1,3}(\.\d{1,3}){3}$');

String _prepare(String url) {
  final lower = url.toLowerCase();
  for (final prefix in const ['feed://', 'pcast://', 'pcast:', 'itpc://', 'podcast://', 'antennapod-subscribe://']) {
    if (lower.startsWith(prefix)) return _prepare(url.substring(prefix.length));
  }
  // feed:https://… names the scheme after it.
  if (lower.startsWith('feed:')) return _prepare(url.substring('feed:'.length));
  if (lower.contains('antennapod.org/deeplink/subscribe')) {
    if (Uri.tryParse(url)?.queryParameters['url'] case final inner?) return _prepare(inner);
  }
  if (lower.contains('subscribeonandroid.com/')) return _prepare(url.replaceFirst(RegExp(r'(www\.)?subscribeonandroid\.com/', caseSensitive: false), ''));
  if (!(lower.startsWith('http://') || lower.startsWith('https://'))) return 'http://$url';
  return url;
}

SourceRef sourceOf(YouTubeLink link) => SourceRef(switch (link.kind) {
  SourceKind.video => SourceRefKind.video,
  SourceKind.playlist => SourceRefKind.playlist,
  SourceKind.channel => SourceRefKind.channel,
}, link.id, link.url);

/// [videos] as the library keeps them, less those listed with no title:
/// private, deleted or not out yet, they come once they have one.
List<YouTubeVideo> youtubeVideos(List<Video> videos) => [
  for (final v in videos)
    if (v.title case final title?)
      (id: v.id, title: title, seconds: v.durationSeconds, channelId: v.channelId, channel: v.channel, live: v.live, published: v.published),
];

final class Podcasts extends ChangeNotifier {
  Podcasts(this.library, this._downloads, this._youtube, [PodcastDirectory? directory])
    : _directory = directory ?? PodcastDirectory(),
      _ownsDirectory = directory == null;

  final Library library;

  /// Whether the listener has a paid plan, which following YouTube
  /// playlists and channels takes, on this device as in the Cloud; null
  /// while the account isn't known yet. Set where the account is.
  bool? Function() paid = () => null;

  /// Whether [podcast], a YouTube playlist or channel on this device, gets
  /// no new videos for want of a plan; what it has still plays.
  bool paused(Podcast podcast) => podcast.kind == PodcastKind.youtubeFeed && podcast.followed && paid() == false;

  /// Whether [podcast] can bring new episodes, to notify of say: it
  /// [Podcast.refreshes], and isn't [paused].
  bool bringsNew(Podcast podcast) => podcast.refreshes && !paused(podcast);

  /// Whether [episode] plays alone for want of a plan: it's of a YouTube
  /// playlist, channel or podcast of the listener's own, whose episodes
  /// Free plays one at a time, never queued or one after another. Single
  /// videos and podcasts aren't.
  bool playsAlone(PodcastEpisode episode) => paid() == false && switch (library.podcast(episode.podcastId)) {
    Podcast(kind: PodcastKind.youtubeFeed || PodcastKind.own) => true,
    _ => false,
  };

  /// Whether [episode] may be downloaded, with its picture when [video]: on
  /// Free, podcasts only, nothing from YouTube.
  bool mayDownload(PodcastEpisode episode, {bool video = false}) =>
    paid() != false || (video ? episode.pictureVideoId : episode.youtubeId) == null;

  /// The plan is known, or came back: playlists and channels on this
  /// device catch up on what they missed while paused.
  void planChanged() {
    notifyListeners();
    switch (paid()) {
      case true:
        for (final show in library.podcasts.where((p) => p.kind == PodcastKind.youtubeFeed)) {
          unawaited(refresh(show, inTurn: true));
        }
      case false || null:
    }
  }

  final Downloads _downloads;
  final YouTubeService _youtube;
  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30)
    ..userAgent = userAgent;
  final PodcastDirectory _directory;
  final bool _ownsDirectory;
  final _life = CancellationToken();

  /// Shows being refreshed now.
  final refreshing = <int>{};
  bool get refreshingAll => _all != null;
  Future<void>? _all;
  DateTime? _lastAll;

  /// Shows whose feed couldn't be reached at all the last time: no
  /// network, or their server is down. They try again on their own, less
  /// and less often, until they answer.
  final _unreached = <int>{};
  Timer? _retry;
  var _retryIn = _firstRetry;
  static const _firstRetry = Duration(seconds: 15);
  static const _lastRetry = Duration(minutes: 5);

  /// Whether no show's feed could be reached: the network is gone. The
  /// library shows what it has here.
  bool get offline {
    if (_unreached.isEmpty) return false;
    return library.podcasts.where((p) => p.refreshes).every((p) => _unreached.contains(p.id));
  }

  void _reached(int podcast, bool reached) {
    final changed = reached ? _unreached.remove(podcast) : _unreached.add(podcast);
    if (!changed) return;
    if (_unreached.isEmpty) {
      _retry?.cancel();
      _retry = null;
      _retryIn = _firstRetry;
    } else {
      _retryLater();
    }
    notifyListeners();
  }

  /// Tries the shows that couldn't be reached again in a while, unless a
  /// try is due already.
  void _retryLater() {
    if (_unreached.isEmpty || _retry != null || _life.isCancelled) return;
    _retry = Timer(_retryIn, () {
      _retry = null;
      final shows = [for (final id in _unreached) ?library.podcast(id)];
      _unreached.removeWhere((id) => !shows.any((p) => p.id == id && p.refreshes));
      unawaited(Future.wait([for (final show in shows) refresh(show, inTurn: true)]).whenComplete(_retryLater));
    });
    final next = _retryIn * 2;
    _retryIn = next > _lastRetry ? _lastRetry : next;
  }

  /// Opens the feed at [url] to look at: the show in the library, or added
  /// to it unfollowed, with its episodes.
  Future<Podcast> open(Uri url, CancellationToken token, {bool follow = false}) async {
    final known = library.podcastByUrl(url.toString());
    if (known != null) {
      if (follow) library.follow(known.id);
      return library.podcast(known.id)!;
    }
    final fetch = await fetchFeed(_http, url, _life.merge(token));
    final feed = fetch.feed!;
    final at = fetch.url.toString();
    // The feed moved, or says it did: the show may be in the library under
    // its new address.
    for (final there in [at, ?feed.newFeedUrl]) {
      if (library.podcastByUrl(there) case final moved?) {
        if (follow) library.follow(moved.id);
        return library.podcast(moved.id)!;
      }
    }
    final show = library.subscribe(at, feed, etag: fetch.etag, lastModified: fetch.lastModified, follow: follow);
    unawaited(_appleArtwork(show.id));
    return show;
  }

  /// Opens a public Listenjar-hosted podcast [hostedId]: uses its RSS feed
  /// when published in Cloud, and falls back to the public API
  /// (`GET /feeds/:id` + `GET /feeds/:id/episodes`) for Local-plan custom
  /// podcasts that keep zero bytes in Listenjar's media bucket.
  Future<Podcast> openHosted(String hostedId, Uri rssUri, CancellationToken token, {bool follow = false}) async {
    try {
      return await open(rssUri, token, follow: follow);
    } catch (_) {
      final client = http.Client();
      final api = apiClient(currentConfig().api, client, () => null);
      try {
        final feed = await api.getFeed(id: hostedId);
        if (feed.source case final source?) {
          final link = parseYouTubeLink(source.url);
          if (link != null) return openYouTubeNow(link, title: feed.title, artworkUrl: feed.imageUrl) ?? (await openChannel(link, token)).$1;
        }
        final episodes = await api.listPublicFeedEpisodes(id: hostedId);
        final show = library.openPublicPodcast(
          feedId: hostedId,
          title: feed.title,
          artworkUrl: feed.imageUrl,
          follow: follow,
        );
        for (final ep in episodes.reversed) {
          final link = parseYouTubeLink(ep.sourceUrl);
          if (link == null || link.kind != SourceKind.video) continue;
          library.addOwnVideo(
            show.id,
            videoId: link.id,
            title: ep.title,
            duration: ep.durationSeconds == null ? null : Duration(seconds: ep.durationSeconds!),
            addedAt: DateTime.tryParse(ep.publishedAt),
            inFeed: true,
          );
        }
        return library.podcast(show.id)!;
      } finally {
        client.close();
      }
    }
  }

  Future<Podcast> follow(Uri url, CancellationToken token) => open(url, token, follow: true);

  /// Follows [podcast]. A YouTube playlist or channel takes a plan, and its
  /// whole listing comes now, in the background.
  void followShow(Podcast podcast) {
    final youtube = podcast.kind == PodcastKind.youtubeFeed;
    if (youtube && paid() != true) throw StateError('Following YouTube playlists and channels takes a plan');
    library.follow(podcast.id);
    if (youtube) unawaited(refresh(library.podcast(podcast.id)!));
  }

  /// Stops following [podcast]; its downloads and the artwork kept here go
  /// with it.
  Future<void> unfollow(Podcast podcast) async {
    await _deleteArtwork(podcast);
    for (final e in library.episodes(podcast.id, filter: EpisodeFilter.downloaded)) {
      await _downloads.leave(e);
    }
    await _downloads.deleteFiles(library.unsubscribe(podcast.id));
  }

  /// Empties the library ([Library.forget]): every show goes, with its
  /// downloads, those running first, and the artwork kept here. Settings
  /// stay.
  Future<void> forgetAll() async {
    for (final e in library.unfinishedDownloads()) {
      await _downloads.delete(e);
    }
    await _downloads.deleteFiles(library.forget());
    final artwork = Directory('${library.directory.path}/artwork');
    if (await artwork.exists()) await artwork.delete(recursive: true);
    _unreached.clear();
    _retry?.cancel();
    _retry = null;
    _retryIn = _firstRetry;
    notifyListeners();
  }

  /// Refreshes every followed feed, unless they were refreshed in the last
  /// few minutes and [force] isn't set; one pass at a time.
  Future<void> refreshAll({bool force = false}) {
    if (_all case final running?) return running;
    if (!force && _lastAll != null && DateTime.now().difference(_lastAll!) < _fresh) return Future.value();
    final pass = _refreshAll().whenComplete(() {
      _all = null;
      _lastAll = DateTime.now();
      notifyListeners();
    });
    _all = pass;
    notifyListeners();
    return pass;
  }

  /// Once nothing is being refreshed any more, nor waits to know the plan.
  Future<void> settled() async {
    while (paid() == null || refreshingAll || refreshing.isNotEmpty) {
      final change = Completer<void>();
      void changed() {
        if (!change.isCompleted) change.complete();
      }

      addListener(changed);
      await change.future;
      removeListener(changed);
    }
  }

  Future<void> _refreshAll() async {
    // Those the listener waits to hear of first: iOS gives a refresh in the
    // background half a minute.
    final (telling, quiet) = (
      library.podcasts.where((p) => p.refreshes && p.notify),
      library.podcasts.where((p) => p.refreshes && !p.notify),
    );
    final shows = [...telling, ...quiet];
    var next = 0;
    Future<void> worker() async {
      while (next < shows.length && !_life.isCancelled) {
        await refresh(shows[next++], inTurn: true);
      }
    }

    await Future.wait([for (var i = 0; i < _refreshWorkers; i++) worker()]);
    await _askWaiting();
    library.forgetUnfollowed();
  }

  final _turns = Slots(_refreshWorkers);
  final _catalogues = Slots(_catalogueReads);

  /// Refreshes [podcast]'s feed, tells the listener of its new episodes and
  /// downloads them if it's set to. Failures are kept on the show, not
  /// thrown. Unasked, it waits its turn ([inTurn]).
  Future<void> refresh(Podcast podcast, {bool inTurn = false}) async {
    // A playlist or channel here waits for a plan ([paused]), or for the
    // account to be known.
    if (podcast.kind == PodcastKind.youtubeFeed && paid() != true) return;
    if (!podcast.refreshes || !refreshing.add(podcast.id)) return;
    notifyListeners();
    // Its feed's server did: from then on, only YouTube may not.
    var answered = false;
    // Just followed, or not yet scanned whole for dates, a playlist or
    // channel lists whole: 3,000 videos take YouTube 15 seconds.
    final first = podcast.kind == PodcastKind.youtubeFeed && podcast.refreshedAt == null;
    final whole = first || podcast.kind == PodcastKind.youtubeFeed && !library.youtubeDated(podcast.id);
    Future<void> read() async {
      // The listener signed out before its turn came.
      if (library.podcast(podcast.id) == null) return;
      if (podcast.kind == PodcastKind.youtubeFeed) {
        final added = await _refreshYouTube(
          podcast.id,
          parseYouTubeLink(podcast.feedUrl)!,
          _life.merge(TimeoutCancellationToken(Duration(minutes: whole ? 15 : 2))),
          named: true,
          first: first,
          whole: whole,
        );
        _reached(podcast.id, true);
        if (!first) await tellOfNew(library, added);
        return;
      }
      final token = _life.merge(TimeoutCancellationToken(const Duration(minutes: 2)));
      if (podcast.feedUrl.startsWith('listenjar:public/')) {
        final hostedId = podcast.feedUrl.substring('listenjar:public/'.length);
        final had = {for (final e in library.episodes(podcast.id)) e.id};
        await openHosted(hostedId, hostedFeed(hostedId), token, follow: podcast.followed);
        answered = true;
        _reached(podcast.id, true);
        await tellOfNew(library, [for (final e in library.episodes(podcast.id)) if (!had.contains(e.id)) e]);
        return;
      }
      final (etag, modified) = library.validators(podcast.id);
      final fetch = await fetchFeed(_http, Uri.parse(podcast.feedUrl), token, etag: etag, lastModified: modified);
      answered = true;
      _reached(podcast.id, true);
      final added = library.refreshed(podcast.id, fetch);
      unawaited(_appleArtwork(podcast.id));
      await tellOfNew(library, added);
      if (added.isNotEmpty) await _downloads.downloadNew(added);
    }

    try {
      // Apart, so a catalogue of thousands keeps no other show waiting.
      final turns = whole ? _catalogues : inTurn ? _turns : null;
      await (turns?.use(_life, read) ?? read());
    } on CancelledException {
      if (!_life.isCancelled) {
        library.refreshFailed(podcast.id, podcast.kind == PodcastKind.rss ? 'The RSS feed took too long to answer' : 'YouTube took too long to answer');
      }
    } catch (e, stack) {
      // Unreachable says nothing about the show itself: it tries again on
      // its own, and the network may be what's gone.
      _log.warning('Refreshing show ${podcast.id} failed', e, stack);
      final youtube = answered || podcast.kind == PodcastKind.youtubeFeed;
      library.refreshFailed(podcast.id, unreachable(e) ? (youtube ? 'YouTube didn’t answer' : 'its server didn’t answer') : e);
      _reached(podcast.id, answered || !unreachable(e));
    } finally {
      refreshing.remove(podcast.id);
      notifyListeners();
    }
  }

  /// Asks YouTube whether the single videos kept here that were live, or
  /// still to come, have ended and play.
  Future<void> _askWaiting() async {
    for (final e in library.waiting()) {
      if (_life.isCancelled) return;
      // Not before it starts.
      if (e.startsAt case final at? when at.isAfter(DateTime.now())) continue;
      try {
        await videoPage(e.videoId!, TimeoutCancellationToken(const Duration(seconds: 30)));
      } catch (error) {
        _log.info('Couldn’t ask for video ${e.videoId}', error);
      }
    }
  }

  // Apple's copies of episode artwork.

  /// Apple's directory asked one show at a time, a few seconds apart: it
  /// answers about 20 requests a minute.
  Future<void> _apple = Future.value();

  /// Points [podcast]'s episodes at Apple's copies of their artwork
  /// ([PodcastEpisode.appleArtworkUrl]), as Apple Podcasts shows them: a
  /// feed's own image host may not answer where the listener is, and links
  /// 3000 px originals. The show's Apple id is looked for once, again a
  /// week after Apple didn't list it; its episodes are asked for while any
  /// of the latest lacks Apple's picture, at most hourly. Failures wait for
  /// the next refresh.
  Future<void> _appleArtwork(int podcast) => _apple = _apple.then((_) async {
    final show = library.podcast(podcast);
    if (show == null || show.kind != PodcastKind.rss || show.cloudFeedId != null || _life.isCancelled) return;
    final since = switch (show.appleCheckedAt) {
      final at? => DateTime.now().difference(at),
      null => null,
    };
    final asking = switch (show.appleId) {
      null => true,
      0 => since == null || since > const Duration(days: 7),
      _ => (since == null || since > const Duration(hours: 1)) && library.missesAppleArtwork(podcast),
    };
    if (!asking) return;
    try {
      final token = _life.merge(TimeoutCancellationToken(const Duration(minutes: 1)));
      final id = switch (show.appleId) {
        final id? when id > 0 => id,
        _ => await _directory.appleId(show.title, show.feedUrl, token),
      };
      final art = id == null ? const <AppleEpisodeArt>[] : await _directory.episodeArtwork(id, token);
      if (library.podcast(podcast) != null) library.appleAnswered(podcast, id ?? 0, art);
    } catch (e) {
      _log.fine('Apple’s artwork for ${show.feedUrl} failed', e);
    }
    await Future<void>.delayed(const Duration(seconds: 3));
  });

  // YouTube videos.

  /// What YouTube says of the video [id], kept wherever it is in the library.
  Future<VideoPage> videoPage(String id, CancellationToken token) async {
    final merged = _life.merge(token);
    final page = await traced(
      _log,
      'video $id',
      () async => (await _youtube.session(merged)).video(id, merged),
      describe: (p) => p.unavailable ?? p.live?.name ?? 'plays',
    );
    if (page.title case final title?) {
      library.youtubeVideoSaid(
        id,
        title: title,
        channel: page.channel,
        channelId: page.channelId,
        description: page.description,
        publishedAt: page.publishedAt,
        duration: page.durationSeconds == null ? null : Duration(seconds: page.durationSeconds!),
        live: page.live,
        startsAt: page.startsAt,
      );
    }
    return page;
  }

  /// The YouTube video [link] as a show of one episode, in the library if
  /// [follow]; with nothing [found] of it by search, YouTube is asked. One
  /// that doesn't play throws YouTube's reason.
  Future<PodcastEpisode> youtubeVideo(YouTubeLink link, CancellationToken token, {SearchResult? found, bool follow = false}) async {
    if (found != null) return youtubeVideoNow(link, found, follow: follow);
    final page = await videoPage(link.id, token);
    if (page.unavailable case final reason?) throw VideoUnavailable(reason);
    return keepVideo(link, page, follow: follow);
  }

  /// [youtubeVideo], at once, with what search [found]; playing it or opening
  /// its page fills in what that doesn't say.
  PodcastEpisode youtubeVideoNow(YouTubeLink link, SearchResult found, {bool follow = false}) {
    final show = library.addYouTubeVideo(
      videoId: link.id,
      title: found.title,
      channel: found.channel ?? 'YouTube',
      channelId: found.channelId,
      artworkUrl: found.thumbnailUrl,
      duration: found.length,
      description: found.description ?? '',
      publishedAt: found.publishedAt,
      published: found.published,
      live: found.live,
      follow: follow,
    );
    return library.episodes(show.id).first;
  }

  /// The video [link], which YouTube says [page] of, as a show of one
  /// episode, in the library if [follow].
  PodcastEpisode keepVideo(YouTubeLink link, VideoPage page, {bool follow = false}) {
    final show = library.addYouTubeVideo(
      videoId: link.id,
      title: page.title ?? 'YouTube video ${link.id}',
      channel: page.channel ?? 'YouTube',
      channelId: page.channelId,
      artworkUrl: page.artworkUrl,
      duration: page.durationSeconds == null ? null : Duration(seconds: page.durationSeconds!),
      description: page.description,
      publishedAt: page.publishedAt,
      live: page.live,
      startsAt: page.startsAt,
      follow: follow,
    );
    return library.episodes(show.id).first;
  }

  /// The channel the video [episode] is from, which YouTube is asked for.
  Future<YouTubeLink> channelOf(PodcastEpisode episode, CancellationToken token) async {
    final id = (await videoPage(episode.videoId!, token)).channelId;
    return id == null ? throw StateError('YouTube doesn’t say whose video it is') : channelLink(id);
  }

  /// The channel whose playlist, or video, [show] is, which YouTube is asked
  /// for.
  Future<YouTubeLink> channelOfShow(Podcast show, CancellationToken token) async {
    final source = show.source!;
    if (source.kind == SourceKind.video) return channelOf(library.episodes(show.id).first, token);
    final merged = _life.merge(token);
    final id = (await (await _youtube.session(merged)).firstPage(sourceOf(source), merged)).owner?.id ?? (await ownerOf(show, merged))?.id;
    if (id == null) throw StateError('YouTube doesn’t say whose playlist it is');
    library.describeYouTubeFeed(show.id, channelId: id);
    return channelLink(id);
  }

  /// The channel of the playlist [show], which its page on YouTube doesn't
  /// say: a release's artist, as a rule. YouTube is asked for it.
  Future<({String id, String name})?> ownerOf(Podcast show, CancellationToken token) async {
    final merged = _life.merge(token);
    final owner = await (await _youtube.session(merged)).playlistOwner(sourceOf(show.source!), merged);
    if (owner != null) _describeOwner(show, owner);
    return owner;
  }

  /// What a Listenjar feed says of its author stays.
  void _describeOwner(Podcast show, ({String id, String name}) owner) => library.describeYouTubeFeed(
    show.id,
    author: show.kind == PodcastKind.youtubeFeed ? owner.name : null,
    channelId: owner.id,
  );

  // Podcasts of the listener's own, on this device.

  /// Adds the YouTube video [link] to [own], a podcast of the listener's
  /// own on this device, looking its title up unless given. Null when it's
  /// already there.
  Future<PodcastEpisode?> addToOwn(Podcast own, YouTubeLink link, CancellationToken token, {String? title, Duration? duration}) async {
    if (paid() != true) throw StateError('Podcasts of your own take a plan');
    var name = title;
    LiveState? live;
    if (name == null) {
      final page = await videoPage(link.id, token);
      if (page.unavailable case final reason?) throw VideoUnavailable(reason);
      name = page.title ?? 'YouTube video ${link.id}';
      live = page.live;
    }
    _log.info('Adding video ${link.id} to own podcast ${own.id}');
    return library.addOwnVideo(own.id, videoId: link.id, title: name, duration: duration, live: live);
  }

  /// Makes [picture] the artwork of [own], a podcast of the listener's own
  /// on this device: squared, as for podcast apps, and kept beside the
  /// library.
  Future<void> setOwnArtwork(Podcast own, Uint8List picture) async {
    final dir = Directory('${library.directory.path}/artwork');
    await dir.create(recursive: true);
    // A new name each time, so the old picture isn't shown from cache.
    final file = File('${dir.path}/own-${own.id}-${DateTime.now().millisecondsSinceEpoch}.jpg');
    await file.writeAsBytes(await podcastArtwork(picture));
    await _deleteArtwork(own);
    library.setArtwork(own.id, file.uri.toString());
  }

  /// The artwork at [url], a picture on the web or one kept here.
  Future<Uint8List?> artworkBytes(String? url) async {
    final uri = url == null ? null : Uri.tryParse(url);
    if (uri == null) return null;
    try {
      if (uri.isScheme('file')) return await File.fromUri(uri).readAsBytes();
      final request = await _http.getUrl(uri);
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>();
        return null;
      }
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add);
      return builder.takeBytes();
    } catch (e) {
      _log.warning('Couldn’t read artwork $url', e);
      return null;
    }
  }

  /// Deletes the artwork kept here for [show], if any.
  Future<void> _deleteArtwork(Podcast show) async {
    if (show.artworkUrl case final url? when url.startsWith('file:')) {
      final file = File.fromUri(Uri.parse(url));
      if (file.path.startsWith(library.directory.path) && await file.exists()) await file.delete();
    }
  }

  // YouTube playlists and channels, on this device.

  /// The YouTube channel [link], as its page on YouTube says, to look at:
  /// the show in the library, or added to it unfollowed.
  Future<(Podcast, ChannelPage)> openChannel(YouTubeLink link, CancellationToken token) async {
    final merged = _life.merge(token);
    final page = await (await _youtube.session(merged)).channel(sourceOf(link), merged);
    final show = openYouTubeNow(channelLink(page.id), title: page.title, artworkUrl: page.artworkUrl)!;
    _describeChannel(show, page);
    return (library.podcast(show.id)!, page);
  }

  /// What its page on YouTube says of the channel [show], asked for.
  Future<ChannelPage> channelPage(Podcast show, CancellationToken token) async {
    final merged = _life.merge(token);
    final page = await (await _youtube.session(merged)).channel(sourceOf(show.source!), merged);
    _describeChannel(show, page);
    return page;
  }

  /// A channel followed keeps the name and description it has.
  void _describeChannel(Podcast show, ChannelPage page) {
    final looking = !show.followed && show.kind == PodcastKind.youtubeFeed;
    library.describeYouTubeFeed(
      show.id,
      title: looking ? page.title : null,
      author: looking ? page.title : null,
      description: looking ? page.description : null,
      artworkUrl: page.artworkUrl,
      tabs: page.tabs,
    );
  }

  /// Opens the YouTube video, playlist or channel [link] to look at: the
  /// show in the library, or added to it unfollowed with what search [found]
  /// of it. A playlist or channel has no videos yet: those list as the
  /// listener scrolls ([YouTubeListing]). [owner] is the channel whose page
  /// lists the playlist [link]. Null when YouTube has to be asked first: what
  /// a video is, or which channel a @handle is.
  Podcast? openYouTubeNow(YouTubeLink link, {SearchResult? found, String? title, String? artworkUrl, ({String id, String name})? owner}) {
    final known = library.podcastBySource(link.url);
    if (owner != null && known != null && known.channelId == null) _describeOwner(known, owner);
    if (known != null && known.followed) return known;
    if (link.kind == SourceKind.video) {
      if (found == null) return known;
      return library.podcast(youtubeVideoNow(link, found).podcastId);
    }
    final channel = link.kind == SourceKind.channel;
    if (channel && !youtubeChannelId.hasMatch(link.id)) return null;
    final name = title ?? found?.title;
    return library.openYouTubeFeed(
      url: link.url,
      title: name ?? known?.title ?? kindLabel(link.kind),
      author: owner?.name ?? (channel && name != null ? name : kindLabel(link.kind)),
      artworkUrl: _bigAvatar(artworkUrl ?? found?.thumbnailUrl),
      numbered: !channel,
      channelId: owner?.id,
    );
  }

  /// [channel]'s [tab] that YouTube keeps as a playlist, as a show to look at
  /// on its page ([Podcast.tabOf]).
  Podcast openTab(Podcast channel, ChannelTab tab) {
    final id = channel.source!.id;
    return library.openYouTubeFeed(
      url: tabList(id, tab).url,
      title: channel.title,
      author: channel.title,
      artworkUrl: channel.artworkUrl,
      numbered: false,
      channelId: id,
    );
  }

  /// A channel's picture as search has it, 88 or 176 pixels, at the size of
  /// artwork.
  static String? _bigAvatar(String? url) =>
    url != null && RegExp(r'^https://yt3\.').hasMatch(url) ? url.replaceFirst(RegExp(r'=s\d+-'), '=s900-') : url;

  /// Follows the YouTube playlist or channel [link] on this device: its
  /// videos list as episodes and stream from YouTube, with no upload and no
  /// Listenjar feed. The whole listing comes in the background; refreshes
  /// add new videos.
  Future<Podcast> followYouTube(YouTubeLink link, CancellationToken token, {SearchResult? found}) => traced<Podcast>(
    _log,
    'follow YouTube ${link.kind.name} ${link.id}',
    () async {
      if (paid() != true) throw StateError('Following YouTube playlists and channels takes a plan');
      // Followed already: that show, not a second one.
      final show = openYouTubeNow(link, found: found) ?? (await openChannel(link, token)).$1;
      if (show.followed) {
        _log.info('${link.url} is show ${show.id} already');
      } else {
        followShow(show);
      }
      return library.podcast(show.id)!;
    },
    describe: (p) => 'show ${p.id}',
  );

  /// Lists the videos of [link], a followed playlist, again, or a
  /// channel's newest uploads, and keeps the new ones in [podcast], less
  /// what's still live or has no title yet, and a channel's Shorts; the
  /// [first] time, all of them,
  /// its back catalogue. A playlist [named] by YouTube takes its name, owner
  /// and picture from there. Returns the episodes it hadn't.
  Future<List<PodcastEpisode>> _refreshYouTube(int podcast, YouTubeLink link, CancellationToken token, {required bool named, required bool first, required bool whole}) async {
    final session = await _youtube.session(token);
    final channel = link.kind == SourceKind.channel;
    final snapshot = await session.snapshot(sourceOf(link), token, pages: channel && !whole ? 1 : null);
    var listed = [for (final v in snapshot.videos) if (v.title != null) v];
    if (channel) {
      final here = {for (final e in library.episodes(podcast)) ?e.videoId};
      final shorts = await session.shortsAmong(link.id, listed, known: here.contains, token: token);
      listed = [for (final v in listed) if (!shorts.contains(v.id)) v];
    }
    // A channel's listing is its uploads playlist, named for that: it keeps
    // the name and picture it was followed with.
    if (channel && first) {
      final page = await session.channel(sourceOf(link), token);
      library.describeYouTubeFeed(
        podcast,
        title: page.title,
        author: page.title,
        description: page.description,
        artworkUrl: page.artworkUrl,
        tabs: page.tabs,
      );
    }
    return library.youtubeFeedRefreshed(
      podcast,
      title: named && !channel ? snapshot.title : null,
      artworkUrl: named && !channel ? snapshot.artworkUrl : null,
      author: named && !channel ? snapshot.owner?.name : null,
      channelId: channel ? null : snapshot.owner?.id,
      videos: youtubeVideos(listed),
      dated: !first,
      numbered: !channel,
      whole: whole || !channel,
    );
  }

  // The listener's Listenjar feeds.

  /// The account was deleted, and its feeds with it: lets go of every
  /// podcast of the listener's own that was one, and its downloads.
  Future<void> forgetCloud() async {
    for (final show in library.podcasts.where((p) => p.isOwn && p.cloudFeedId != null).toList()) {
      await unfollow(show);
    }
  }

  // OPML.

  /// Every followed podcast's RSS feed as OPML, the format every podcast app
  /// imports, and [hosted]: the listener's own Listenjar RSS feeds, of
  /// YouTube channels, playlists and podcasts of their own.
  String exportOpml({List<({String title, String url, String? page})> hosted = const []}) {
    final builder = XmlBuilder()..processing('xml', 'version="1.0" encoding="UTF-8"');
    builder.element('opml', attributes: {'version': '2.0'}, nest: () {
      builder.element('head', nest: () {
        builder.element('title', nest: 'Listenjar subscriptions');
        builder.element('dateCreated', nest: HttpDate.format(DateTime.now()));
      });
      builder.element('body', nest: () {
        // Another listener's public podcast is followed by its Listenjar
        // address, which only Listenjar reads.
        for (final p in library.podcasts.where((p) => p.kind == PodcastKind.rss && !p.feedUrl.startsWith('listenjar:'))) {
          builder.element('outline', attributes: {
            'type': 'rss',
            'text': p.title,
            'title': p.title,
            'xmlUrl': p.feedUrl,
            if (p.link != null) 'htmlUrl': p.link!,
          });
        }
        for (final feed in hosted) {
          builder.element('outline', attributes: {
            'type': 'rss',
            'text': feed.title,
            'title': feed.title,
            'xmlUrl': feed.url,
            if (feed.page != null) 'htmlUrl': feed.page!,
          });
        }
      });
    });
    return builder.buildDocument().toXmlString(pretty: true);
  }

  /// Follows every feed in [opml]; returns how many it followed and how
  /// many failed.
  Future<(int, int)> importOpml(String opml) async {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(opml);
    } on XmlException {
      throw const NotAFeed('That isn’t an OPML file');
    }
    final urls = {
      for (final outline in doc.findAllElements('outline'))
        if (outline.getAttribute('xmlUrl') case final url? when feedUrl(url) != null) feedUrl(url)!,
    }.toList();
    var followed = 0;
    var failed = 0;
    var next = 0;
    Future<void> worker() async {
      while (next < urls.length && !_life.isCancelled) {
        final url = urls[next++];
        try {
          await follow(url, TimeoutCancellationToken(const Duration(minutes: 1)));
          followed++;
        } catch (_) {
          failed++;
        }
      }
    }

    await Future.wait([for (var i = 0; i < _refreshWorkers; i++) worker()]);
    return (followed, failed);
  }

  @override
  void dispose() {
    _retry?.cancel();
    _life.cancel();
    _http.close(force: true);
    if (_ownsDirectory) _directory.close();
    super.dispose();
  }
}
