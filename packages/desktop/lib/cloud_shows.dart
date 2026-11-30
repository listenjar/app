// The library and the signed-in listener's Listenjar feeds (feeds.dart), in
// step. Every show starts on this device: a YouTube playlist or channel
// lists its videos here and streams them, a podcast of the listener's own
// takes the videos they add (podcasts.dart). On a plan with Listenjar
// Cloud, each also gets a Listenjar feed ([CloudShows._host]): this device
// fetches its videos from YouTube and uploads their audio (sync.dart), and
// once the feed has an RSS address the show becomes that RSS show in place
// ([Podcasts.followCloud]), a classic podcast that syncs between the
// listener's devices like any other (backend_sync.dart). Shows and feeds
// match by source URL ([canonicalSourceUrl]), whatever the source.
import 'dart:async';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';

import 'account.dart';
import 'backend/api.dart';
import 'feeds.dart';
import 'library.dart';
import 'links.dart' show canonicalSourceUrl;
import 'podcasts.dart';
import 'sync.dart' show PlanLimit;

final _log = Logger('cloud shows');

/// A show that couldn't get a feed is tried again after this.
const _retryHost = Duration(minutes: 30);

/// How long the library settles before shows new to it get feeds.
const _settle = Duration(seconds: 2);

final class CloudShows {
  CloudShows(this._account, this._feeds, this._podcasts) {
    _feeds.addListener(_changed);
    _podcasts.library.addListener(_hostSoon);
    _account.addListener(_hostSoon);
  }

  final Account _account;
  final Feeds _feeds;
  final Podcasts _podcasts;
  Library get _library => _podcasts.library;

  /// Each feed's RSS address, and when its episodes last changed, as last
  /// seen.
  Map<String, (String?, String?)> _seen = const {};

  void _changed() {
    if (_account.user == null) {
      _seen = const {};
      return;
    }
    // What this device kept may be out of date: a show isn't let go over it.
    if (!_feeds.loaded) return;
    _hostSoon();
    final now = {for (final f in _feeds.feeds) f.id: (f.rssUrl, f.changedAt)};
    if (mapEquals(now, _seen)) return;
    final before = _seen;
    _seen = now;
    unawaited(_podcasts.followCloud(_feeds.feeds, removed: _feeds.removed).then((_) async {
      for (final MapEntry(key: id, value: (_, changedAt)) in now.entries) {
        final was = before[id];
        if (was != null && was.$2 != changedAt) await _podcasts.cloudPublished(id);
      }
    }));
  }

  // Hosting.

  Timer? _soon;
  Future<void>? _hosting;
  final _failed = <int, DateTime>{};

  void _hostSoon() {
    _soon?.cancel();
    _soon = Timer(_settle, () => unawaited(_host()));
  }

  /// Whether the plan uploads: signed in, on Listenjar Cloud, with the
  /// feeds loaded so a show isn't given a second one.
  bool get _uploads => _account.user?.storageLimitBytes != null && _account.user?.plan == Plan.paid && _feeds.loaded;

  /// Gives each YouTube playlist, channel and podcast of the listener's own
  /// followed here, but not hosted yet, its Listenjar feed, and each
  /// podcast of their own hosted already the videos added to it here that
  /// its feed lacks.
  Future<void> _host() async {
    if (_hosting != null || !_uploads) return;
    final pass = () async {
      for (final show in [..._library.podcasts]) {
        if (!_uploads) return;
        if (!show.followed) continue;
        final own = _feeds.own.where((f) => f.id == show.cloudFeedId).firstOrNull;
        if (show.cloudFeedId != null && own == null) continue;
        if (show.cloudFeedId == null && show.kind != PodcastKind.youtubeFeed && show.kind != PodcastKind.own) continue;
        if (_failed[show.id] case final at? when DateTime.now().difference(at) < _retryHost) continue;
        try {
          await (own == null ? _feedFor(show) : _addMissing(show, own));
          _failed.remove(show.id);
        } catch (e) {
          _log.warning('Couldn’t bring show ${show.id} to Listenjar Cloud', e);
          _failed[show.id] = DateTime.now();
        }
      }
    }();
    _hosting = pass;
    try {
      await pass;
    } finally {
      _hosting = null;
    }
  }

  /// Makes [show]'s Listenjar feed, or finds the listener's feed of the
  /// same source, and links the two.
  Future<void> _feedFor(Podcast show) async {
    final token = CancellationToken();
    if (show.kind == PodcastKind.youtubeFeed) {
      final source = canonicalSourceUrl(show.feedUrl);
      final feed = _feeds.feeds.where((f) => f.source != null && canonicalSourceUrl(f.source!.url) == source).firstOrNull
        ?? await _feeds.add(show.feedUrl, token);
      _library.setCloudFeed(show.id, feed.id);
      _log.info('Show ${show.id} is Listenjar feed ${feed.id}');
      return;
    }
    // A podcast of the listener's own: its name, its picture and its videos.
    final feed = await _feeds.create(show.title);
    _library.setCloudFeed(show.id, feed.id);
    _log.info('Show ${show.id} is Listenjar feed ${feed.id}');
    if (show.artworkUrl case final url? when url.startsWith('file:')) {
      try {
        await _feeds.setArtwork(feed, await File.fromUri(Uri.parse(url)).readAsBytes());
      } catch (e) {
        _log.warning('Couldn’t upload the artwork of show ${show.id}', e);
      }
    }
    await _addMissing(show, feed);
  }

  /// Videos of podcasts of the listener's own their feeds have, by feed
  /// and source, so a pass doesn't ask about them again.
  final _inFeed = <(String, String)>{};

  /// Adds to [feed] the videos added here to [show], a podcast of the
  /// listener's own, that the feed lacks, oldest first so they list in the
  /// same order. A video added here stays here alone until its feed has
  /// it: one that couldn't be added then (offline, YouTube not answering)
  /// is added on a later pass.
  Future<void> _addMissing(Podcast show, Feed feed) async {
    // Streaming from YouTube under the guid it was added with
    // ([Library.addOwnVideo]), not yet the feed's.
    final here = [
      for (final e in _library.episodes(show.id, oldestFirst: true))
        if (e.guid.startsWith('yt:') && e.link != null && !_inFeed.contains((feed.id, canonicalSourceUrl(e.link!)))) e.link!,
    ];
    if (here.isEmpty) return;
    final there = {for (final e in await _feeds.episodes(feed)) canonicalSourceUrl(e.sourceUrl): e};
    final token = CancellationToken();
    Object? failed;
    for (final link in here) {
      final source = canonicalSourceUrl(link);
      if (there[source] case final episode?) {
        // Its upload never landed, and this is the device that has it.
        if (episode.uploadedAt == null) await _feeds.upload(feed, episode);
      } else {
        try {
          _log.info('Adding $source of show ${show.id} to Listenjar feed ${feed.id}');
          await _feeds.addVideo(feed, link, token);
        } on PlanLimit {
          rethrow;
        } catch (e) {
          _log.warning('Couldn’t add $source to Listenjar feed ${feed.id}', e);
          failed = e;
          continue;
        }
      }
      _inFeed.add((feed.id, source));
    }
    if (failed != null) throw failed;
  }
}
