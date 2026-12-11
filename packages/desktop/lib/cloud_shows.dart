// The library and the signed-in listener's Listenjar feeds (feeds.dart), in
// step, on a plan with the Cloud. A show is the same show here whether or not it is in
// their Cloud: the Cloud only adds uploads (sync.dart), and Listenjar's
// copies play first (stored_audio.dart).
//
// A YouTube playlist or channel in their Cloud is a feed of its source,
// shared by everyone who has it there; it is followed here too
// ([CloudShows._followCloud]). Following syncs between devices through the
// library (backend_sync.dart), in the Cloud or not.
//
// A podcast of the listener's own is their Listenjar feed on every device,
// in the Cloud or not, on a plan with the Cloud (on Local YouTube it stays on
// the device it was made on): one made here gets one ([CloudShows._link]), the
// videos added here go to it ([CloudShows._push]), and those added on
// another device come from it ([CloudShows._pull]). Removing one removes it
// there too ([removeOwnVideo]).
import 'dart:async';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:logging/logging.dart';

import 'account.dart';
import 'backend/api.dart';
import 'feeds.dart';
import 'library.dart';
import 'links.dart' show canonicalSourceUrl, parseYouTubeLink;
import 'podcasts.dart';
import 'sync.dart' show PlanLimit, episodeIdOf;

final _log = Logger('cloud shows');

/// A show that couldn't be brought in step is tried again after this.
const _retry = Duration(minutes: 30);

/// How long the library settles before what changed in it goes up.
const _settle = Duration(seconds: 2);

final class CloudShows {
  CloudShows(this._account, this._feeds, this._podcasts) {
    _feeds.addListener(_feedsChanged);
    _podcasts.library.addListener(_soon);
    _account.addListener(_soon);
  }

  final Account _account;
  final Feeds _feeds;
  final Podcasts _podcasts;
  Library get _library => _podcasts.library;

  /// When each feed's episodes last changed, and whether it was in the
  /// Cloud, as last pulled.
  final _pulled = <String, (String?, bool)>{};

  /// Signed in on any paid plan (Local YouTube or Cloud), with feeds loaded so
  /// custom podcasts sync metadata & artwork cleanly across devices.
  bool get _paidReady => switch (_account.user) {
    User(plan: Plan.paid) => _podcasts.paid() == true && _feeds.loaded,
    _ => false,
  };

  /// Signed in on a plan with Listenjar Cloud (Cloud 10 GB / 100 GB).
  bool get _cloudReady => switch (_account.user) {
    User(plan: Plan.paid, storageLimitBytes: _?) => _paidReady,
    _ => false,
  };

  String? _user;

  void _feedsChanged() {
    if (_account.user?.id != _user) {
      _user = _account.user?.id;
      _pulled.clear();
    }
    _soon();
  }

  Timer? _timer;
  void _soon() {
    _timer?.cancel();
    _timer = Timer(_settle, () => unawaited(_run()));
  }

  /// One pass at a time: pushing and pulling the same show at once would
  /// take a video one just added for one the other removed.
  bool _again = false;
  bool _running = false;

  Future<void> _run() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        await _pass();
      } while (_again);
    } finally {
      _running = false;
    }
  }

  final _failed = <String, DateTime>{};

  bool _resting(String key) => switch (_failed[key]) {
    final at? => DateTime.now().difference(at) < _retry,
    null => false,
  };

  Future<void> _pass() async {
    if (!_paidReady) return;
    if (_cloudReady) await _followCloud();
    // Gone from the list: deleted on another device, or another
    // listener's, from before they signed in here.
    final live = {for (final f in _feeds.own) f.id};
    for (final show in [..._library.podcasts]) {
      final id = show.cloudFeedId;
      if (show.isOwn && id != null && !live.contains(id)) {
        _log.info('Show ${show.id}, Listenjar feed $id, is gone');
        await _podcasts.unfollow(show);
      }
    }
    for (final feed in _feeds.own) {
      if (!_paidReady) return;
      await _step('pull ${feed.id}', () => _pull(feed));
    }
    for (final show in [..._library.podcasts]) {
      if (!_paidReady) return;
      if (!show.isOwn || !show.followed) continue;
      await _step('push ${show.id}', () => _push(show));
    }
  }

  Future<void> _step(String key, Future<void> Function() step) async {
    if (_resting(key)) return;
    try {
      await step();
      _failed.remove(key);
    } on PlanLimit {
      _failed[key] = DateTime.now();
    } catch (e) {
      _log.warning('Couldn’t $key', e);
      _failed[key] = DateTime.now();
    }
  }

  /// Follows here each YouTube playlist and channel in the listener's Cloud
  /// that isn't yet: put there on another device, or the website. A video
  /// in it alone, shared, isn't followed: it's in Make room (plans.dart).
  Future<void> _followCloud() async {
    for (final feed in _feeds.cloud) {
      final source = feed.source;
      if (source == null || source.kind == SourceKind.video) continue;
      if (_library.podcastBySource(source.url)?.followed ?? false) continue;
      final link = parseYouTubeLink(source.url);
      if (link == null) continue;
      await _step('follow ${feed.id}', () async {
        _log.info('Following ${source.url}, in the Cloud');
        await _podcasts.followYouTube(link, TimeoutCancellationToken(const Duration(minutes: 1)));
      });
    }
  }

  /// Brings [feed], a podcast of the listener's own, here: made here if it
  /// isn't, with the videos added on another device, less those removed
  /// there. In their Cloud, the videos this device has that never got
  /// their audio go up from here too.
  Future<void> _pull(Feed feed) async {
    var show = _library.ownByFeed(feed.id);
    if (show == null) {
      show = _library.createOwn(feed.title, cloudFeedId: feed.id, artworkUrl: feed.imageUrl);
      _log.info('Listenjar feed ${feed.id} is show ${show.id}');
    } else if (feed.imageUrl case final url? when url != show.artworkUrl) {
      _library.setArtwork(show.id, url);
    }
    if (_pulled[feed.id] == (feed.changedAt, feed.inCloud)) return;
    final there = await _feeds.episodes(feed);
    final here = _library.ownVideos(show.id);
    final sources = {for (final e in there) canonicalSourceUrl(e.sourceUrl)};
    for (final MapEntry(key: source, value: video) in here.entries) {
      if (video.inFeed && !sources.contains(source)) _library.removeEpisode(video.id);
    }
    // Oldest first, so they list in the same order.
    final added = [...there]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    for (final e in added) {
      if (here.containsKey(canonicalSourceUrl(e.sourceUrl))) continue;
      final link = parseYouTubeLink(e.sourceUrl);
      if (link == null) continue;
      _library.addOwnVideo(
        show.id,
        videoId: link.id,
        title: e.title,
        duration: e.durationSeconds == null ? null : Duration(seconds: e.durationSeconds!),
        addedAt: DateTime.tryParse(e.createdAt),
        inFeed: true,
      );
    }
    _library.inFeed([
      for (final MapEntry(key: source, value: video) in here.entries) if (sources.contains(source)) video.id,
    ]);
    if (feed.inCloud) {
      for (final e in there) {
        // Its upload never landed, or waits for room: every device races
        // to upload it (sync.dart).
        if (e.uploadedAt == null) await _feeds.upload(feed, e);
      }
    }
    _pulled[feed.id] = (feed.changedAt, feed.inCloud);
  }

  /// Sends [show], a podcast of the listener's own, to its Listenjar feed:
  /// made first if it has none, with its name and picture, then the videos
  /// added here that the feed doesn't have yet, oldest first. One that
  /// can't go now (offline, YouTube not answering) goes on a later pass.
  Future<void> _push(Podcast show) async {
    final feed = switch (show.cloudFeedId) {
      null => await _link(show),
      final id => _feeds.own.where((f) => f.id == id).firstOrNull,
    };
    if (feed == null) return;
    final pending = [
      for (final MapEntry(key: source, value: video) in _library.ownVideos(show.id).entries)
        if (!video.inFeed) (source: source, id: video.id),
    ];
    if (pending.isEmpty) return;
    final there = {for (final e in await _feeds.episodes(feed)) canonicalSourceUrl(e.sourceUrl)};
    final token = CancellationToken();
    Object? failed;
    for (final video in pending) {
      if (!there.contains(video.source)) {
        try {
          _log.info('Adding ${video.source} of show ${show.id} to Listenjar feed ${feed.id}');
          await _feeds.addVideo(feed, video.source, token);
        } catch (e) {
          failed = e;
          continue;
        }
      }
      _library.inFeed([video.id]);
    }
    if (failed != null) throw failed;
  }

  /// Makes the Listenjar feed of [show], a podcast of the listener's own
  /// made on this device, out of their Cloud, with its picture.
  Future<Feed> _link(Podcast show) async {
    var feed = await _feeds.create(show.title);
    _library.setCloudFeed(show.id, feed.id);
    _log.info('Show ${show.id} is Listenjar feed ${feed.id}');
    if (show.artworkUrl case final url? when url.startsWith('file:')) {
      try {
        feed = await _feeds.setArtwork(feed, await File.fromUri(Uri.parse(url)).readAsBytes());
      } catch (e) {
        _log.warning('Couldn’t upload the artwork of show ${show.id}', e);
      }
    }
    return feed;
  }
}

/// The listener's Listenjar feed of [show]: a podcast of their own's, or a
/// YouTube playlist's or channel's while it is in their Cloud.
Feed? feedOf(Feeds feeds, Podcast show) {
  if (show.isOwn) return feeds.own.where((f) => f.id == show.cloudFeedId).firstOrNull;
  if (show.kind != PodcastKind.youtubeFeed) return null;
  final source = canonicalSourceUrl(show.feedUrl);
  return feeds.feeds.where((f) => f.source != null && canonicalSourceUrl(f.source!.url) == source).firstOrNull;
}

/// The listener's feeds that aren't a show here yet: made on another
/// device, each is one a moment later ([CloudShows]), and till then its
/// feed, so it never goes missing. A video in their Cloud alone, shared,
/// is an episode and never a show: it's in Make room (plans.dart).
List<Feed> pendingFeeds(Library library, List<Feed> feeds) => [
  for (final f in feeds)
    if (f.source?.kind != SourceKind.video && !(showOf(library, f)?.followed ?? false)) f,
];

/// The show of [feed] in the library, if it is there.
Podcast? showOf(Library library, Feed feed) => switch (feed.source) {
  null => library.ownByFeed(feed.id),
  final source => library.podcastBySource(source.url),
};

/// Removes [episode] from [show], a podcast of the listener's own: from its
/// Listenjar feed first, when it has one, so no device brings it back.
Future<void> removeOwnVideo(Feeds feeds, Library library, Podcast show, PodcastEpisode episode) async {
  if (show.cloudFeedId != null) {
    final feed = feedOf(feeds, show);
    if (feed == null) throw StateError('Sign in to remove it from “${show.title}”');
    if (episode.link case final link?) await feeds.removeVideo(feed, episodeIdOf(canonicalSourceUrl(link)));
  }
  library.removeEpisode(episode.id);
}
