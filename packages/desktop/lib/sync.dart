// The sync engine: keeps each feed in the listener's Cloud in step with its
// YouTube source. Ported from the Listenbox client's Go sync engine
// (crates/sync-engine/sync.go), against the Listenjar API (public.yaml):
//
// 1. Compare what the source holds now (youtube.dart) with the feed's RSS,
//    straight from its bucket, which lists every live episode's source and
//    number. The API isn't asked: only told, when something is to change.
// 2. Remove episodes whose videos left a playlist or channel.
// 3. For every video the feed lacks: resolve it, add it (createEpisode).
//    Audio is stored once per video, so if anyone's feed has it already the
//    episode is live and that's all. Otherwise download it on this computer
//    (transfer.dart), rewrite YouTube's AAC as a regular M4A with the video's
//    chapters in it (faststart.dart), upload it (uploads.dart: createUpload, a PUT straight
//    to R2, completeEpisode), delete the file.
// 4. Say when YouTube answered for each feed (reportChecked, feeds.dart), once
//    for the whole round.
//
// A podcast of the listener's own has no source: its episodes are what they
// added, and the device each was added on uploads its audio. What's still to
// upload is in the journal (transfer.dart).
//
// Only the feeds in the listener's Cloud sync (feeds.dart hands those over);
// a plan that's full, or gone, stops the feed until there's room
// (PlanLimit): an episode the backend holds no room for comes back
// `waiting`.
//
// A source's audio is stored once, for every listener and feed that has it,
// and nothing is locked: no device waits for another, the listener's own or
// anyone else's. Each fetches at once what the RSS lacks and nobody uploaded
// yet; they race, and each step is compare-and-set on the server or in the
// bucket. The upload only creates (If-None-Match), so the first audio to land
// stays, and a device whose PUT gets 412 completes the episode all the same,
// which publishes what landed.
//
// Transient failures retry up to five times with backoff, and a feed the
// network failed all the same syncs again by itself, less and less often, until
// it's back. When YouTube rate-limits the session, the rest waits for the next
// pass. Every feed is checked on each scheduled pass (about hourly,
// schedule.dart), and right away when it is added, even while a pass runs.
//
// Feeds sync side by side: a few at a time ask YouTube what they lack, and
// they take turns at the downloads and uploads, two videos at a time in all.
// One feed's backlog of hundreds of videos never holds up another, and a video
// whose audio someone uploaded already needs no turn at all.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'package:logging/logging.dart';

import 'backend/api.dart';
import 'chapters.dart';
import 'faststart.dart';
import 'links.dart';
import 'net.dart';
import 'rss.dart';
import 'slots.dart';
import 'system_transfers.dart';
import 'transfer.dart';
import 'uploads.dart';
import 'youtube.dart';

final _log = Logger('sync');

/// Videos a feed brings up at once.
const _videoWorkers = 2;

/// Videos all of them download and upload at once. The system goes on with its
/// own while the app doesn't run (system_transfers.dart): the more it has by the
/// time the listener leaves, the better.
int get _transferring => systemTransfers == null ? 2 : 6;

/// Videos asked of YouTube at once.
const _lookUps = 3;

/// Feeds going through their whole show at once: a megabyte of YouTube's to
/// read each, one after another ([YouTube.snapshot]).
const _feedScans = 4;

/// Feeds looking whether there's anything new at all at once: small answers,
/// most of it waiting for them ([YouTube.look]).
const _feedLooks = 8;

const _attempts = 5;

/// How often a show is looked at, or gone through, in one turn: one dropped
/// connection doesn't leave it to the next sync, which on an iPhone may be hours
/// away.
const _scanAttempts = 2;

/// When feeds the network failed sync again, doubling from the first to the
/// second. Short at first: a computer that just woke has no network for a moment.
const _retries = (Duration(seconds: 5), Duration(minutes: 15));

/// Feeds synced this lately aren't synced again on coming to the front, nor
/// when iOS wakes the app ([SyncEngine.catchUp]); as long as the shows in the
/// library aren't refreshed again (podcasts.dart).
Duration fresh = const Duration(minutes: 15);

/// A skipped video (private, removed, live) is asked about again after this.
const _skipMemory = Duration(hours: 24);

/// A show that looks the same is gone through again all the same once this
/// long has passed, and up to half as long again, by its feed: a glance misses
/// a video taken away as another is added, and one from far down that YouTube
/// skipped may play now. Not every show in the same sync.
const _lookFor = Duration(hours: 20);

/// How many videos YouTube lists first, which a look is of.
const _glance = 20;

/// How many of a channel's latest episodes go in the Cloud with it; the ones
/// before come with "Add older episodes".
const cloudLatest = 10;

/// Why the journal skips a video from before the show's start: not once the
/// listener takes the show whole.
const _beforeStart = 'before the show’s start in its RSS feed';

/// Why the journal skips a video too old for [feed]: as [_beforeStart], or
/// for a show that keeps only its latest, of how many, so it's asked for
/// again once that changes.
String _tooOld(Feed feed) => switch (feed.keep) {
  final keep? => '$_beforeStart, at its latest $keep',
  null => _beforeStart,
};

/// A video from before the show's start in the listener's Cloud, or the latest
/// they keep of it: not theirs, and neither is any older one.
final class _BeforeStart implements Exception {
  const _BeforeStart();
}

/// The feed is gone from the listener's Cloud (the API answers 404 for it):
/// removed, or taken out of the Cloud, on another device. Nothing more of it
/// is asked for.
final class _FeedGone implements Exception {
  const _FeedGone();
}

/// A partial download nothing wrote to for this long is deleted, and starts
/// over if it's still wanted: one waiting for room in the Cloud, or for a
/// network, doesn't hold the device's storage for longer.
const _partialFor = Duration(hours: 24);

/// The name of the folder the partial downloads go to (backups.dart: scratch).
const cloudPartials = 'cloud';

/// What the listener's plan doesn't allow: the feed waits until they change it.
final class PlanLimit implements Exception {
  const PlanLimit(this.message, {this.storageFull = false});
  final String message;

  /// 507: the plan's storage is full. Otherwise 402: the plan has no
  /// Listenjar RSS (Free, Local YouTube), which this takes.
  final bool storageFull;

  static const pricing = 'listenjar.com/pricing';

  /// 402 and 507 from the API, as the listener reads them.
  static PlanLimit? of(Object e) => switch (e) {
    ApiStatusException(statusCode: 402) => const PlanLimit(
      'RSS feeds need an RSS plan: $pricing',
    ),
    ApiStatusException(statusCode: 507) => const PlanLimit(
      'Your plan’s storage is full. Remove episodes or pick a bigger plan: $pricing',
      storageFull: true,
    ),
    _ => null,
  };

  @override
  String toString() => message;
}

enum FeedPhase { waiting, scanning, syncing, upToDate, failed }

/// One video on its way up from this device: what is happening to it and
/// how far along it is.
final class VideoSync {
  VideoSync(this.title);
  final String title;
  String stage = 'Looking up';
  double? fraction;
}

/// What the engine is doing with one feed, for the window.
final class FeedSync {
  FeedPhase phase = FeedPhase.waiting;

  /// Episodes in the feed's RSS.
  int episodes = 0;

  /// Videos this pass still has to add, and how many it added or skipped.
  int queued = 0;
  int added = 0;
  int skipped = 0;
  int failed = 0;

  /// Videos a [PlanLimit] stopped: they sync once the plan allows.
  int waiting = 0;

  /// The videos this device is bringing up now, by watch URL, in the order
  /// they started. Each keeps its own stage and progress, so two at once
  /// never take turns in one line.
  final videos = <String, VideoSync>{};

  /// The video in flight that started first: the one a single line follows
  /// until it's done.
  VideoSync? get lead => videos.values.firstOrNull;
  String? get current => lead?.title;
  String? get stage => lead?.stage;
  double? get fraction => lead?.fraction;

  Object? error;

  /// When YouTube last answered for its source.
  DateTime? checkedAt;
}

/// A video a feed lacks, to bring up: its number in a playlist, or the episode
/// it is already, in a podcast of the listener's own.
typedef _Upload = ({Video video, int? number, String? episodeId});

/// A video to bring up as YouTube has it, unless the system has it from before,
/// and its episode: [live] once someone's upload of it landed.
typedef _Found = ({Media? media, String episodeId, bool live});

/// What a feed's RSS says of its live episodes, by their canonical source URL.
typedef _Live = Map<String, ({String sourceUrl, int? number})>;

/// The id of the episode made from [sourceUrl], in every feed.
String episodeIdOf(String sourceUrl) =>
  base64Url.encode(sha256.convert(utf8.encode(sourceUrl)).bytes).replaceAll('=', '');

final class SyncEngine {
  SyncEngine(this._api, this._youtube, this._support) {
    _strays = systemTransfers?.ended.listen((ended) => unawaited(_goOn(handOffOf(ended.id))));
  }

  final _listeners = <void Function()>[];

  /// Called when an episode of [Feed] `feedId` goes live in its RSS: a feed's
  /// first one is when it gets an RSS URL (public.yaml).
  void Function(String feedId)? onPublished;

  /// Called at the end of a round with when YouTube answered for each feed's
  /// source, by the feed's id. Feeds it brings ([updateFeeds]) go next.
  Future<void> Function(Map<String, DateTime> checked)? onChecked;

  /// Called when the API no longer has [Feed] `feedId`, which this device
  /// still lists: the list is to be asked for again.
  void Function(String feedId)? onGone;

  /// Called, at most ten times a second, when any feed's status changes.
  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  final PublicApiClient _api;
  final YouTubeService _youtube;
  final Future<Directory> Function() _support;
  final _life = CancellationToken();

  /// Media servers and uploads, apart from YouTube's API connections.
  final _mediaHttp = HttpClient()
    ..userAgent = null
    ..connectionTimeout = const Duration(seconds: 30)
    ..idleTimeout = const Duration(seconds: 30);

  Journal? _journal;
  Future<Journal>? _opening;
  Timer? _notify;

  /// What the system is done with while no pass waits for it.
  StreamSubscription<SystemEnded>? _strays;

  /// The videos coming up now, by [_key].
  final _bringing = <String, Future<void>>{};

  /// Those brought up since their feed's sync began: it may have read what the
  /// feed has just before.
  final _brought = <String>{};

  List<Feed> _feeds = const [];

  /// Whether [_feeds] is the listener's list yet.
  bool _listed = false;

  /// The feeds a pass is syncing now, each with what stops it alone.
  final _syncing = <String, CancellationToken>{};
  final _status = <String, FeedSync>{};
  bool _running = false;

  /// When every feed was last asked for, unless that was cut short ([stop]).
  DateTime? _askedAt;

  /// Whether the pass running was cut short, with nothing asked for since.
  bool _stopped = false;

  /// When YouTube answered for the feeds, not yet told to [onChecked].
  final _checked = <String, DateTime>{};

  /// By feed, the videos it lacks that YouTube has yet to say more of, by [_key].
  /// Until then it isn't told: the server has this device woken for what no app
  /// has looked for (pushes.dart), and iOS may stop it any time.
  final _unanswered = <String, Set<String>>{};

  /// Tells the round running now of feeds asked for meanwhile.
  void Function()? _asked;

  final _looks = Slots(_feedLooks);
  final _scans = Slots(_feedScans);
  final _asks = Slots(_lookUps);
  final _transfers = Slots(_transferring);

  /// What the next pass syncs: every feed, and some by id.
  bool _all = false;
  final _some = <String>{};

  /// Those our server says have something new, or an episode with no audio yet:
  /// they go first, and are gone through whatever they look like.
  final _news = <String>{};

  /// The next sync of the feeds the network failed, if there are any.
  ({Timer timer, DateTime at})? _retrying;
  Duration _retryIn = _retries.$1;

  /// Waiting for the pass running now, or the one after it, to end.
  final _passed = <Completer<void>>[];

  /// Each feed's RSS as last read, for asking its bucket only whether it
  /// changed since.
  final _rss = <String, ({String url, String? etag, String? lastModified, _Live live})>{};

  FeedSync? statusOf(String feedId) => _status[feedId];

  /// The listener's feeds, first or changed: syncs any new one now, unless
  /// told not to [sync]. The schedule (schedule.dart) asks for the regular
  /// passes.
  void updateFeeds(List<Feed> feeds, {bool sync = true}) {
    final before = {for (final f in _feeds) f.id};
    _feeds = feeds;
    _listed = true;
    // A feed that left takes what was on its way there with it: an upload
    // landing after it would have nothing to belong to.
    _syncing.removeWhere((id, token) {
      if (feeds.any((f) => f.id == id)) return false;
      token.cancel();
      return true;
    });
    final now = {for (final f in feeds) f.id};
    if (systemTransfers case final system? when !before.every(now.contains)) {
      unawaited(system.drop((key) => !now.contains(_feedOf(key))).catchError((Object e) => _log.info('iOS keeps its transfers', e)));
    }
    _status.removeWhere((id, _) => !feeds.any((f) => f.id == id));
    _rss.removeWhere((id, _) => !feeds.any((f) => f.id == id));
    if (sync) _syncFeeds([for (final f in feeds) if (!before.contains(f.id)) f.id]);
    _changed();
  }

  /// Syncs every feed now, each one already syncing right after, and
  /// completes when the pass is done: a scheduled sync, or Sync now
  /// (Feeds.sync). A pass already under way may have asked YouTube before
  /// what's new there, so waiting for it alone isn't a sync.
  Future<void> syncAndWait() {
    if (_life.isCancelled) return Future.value();
    final passed = Completer<void>();
    _passed.add(passed);
    syncNow();
    return passed.future;
  }

  /// Runs a pass over every feed, or another right after the current one.
  void syncNow() {
    _all = true;
    _askedAt = DateTime.now();
    _kick();
  }

  /// Whether every feed was asked for in the last while ([fresh]).
  bool get caughtUp => switch (_askedAt) {
    final at? => DateTime.now().difference(at) < fresh,
    null => false,
  };

  /// Syncs every feed unless that began lately ([caughtUp]), and then only
  /// those the network failed, if they're due; completes when nothing syncs
  /// any more. For an app that was away: timers stand still while the computer
  /// or the phone sleeps, and iOS suspends the app.
  Future<void> catchUp() {
    if (_life.isCancelled || !_listed) return Future.value();
    if (!_running) closeIdle(_mediaHttp);
    if (!caughtUp) return syncAndWait();
    if (_retrying case (timer: _, :final at) when !DateTime.now().isBefore(at)) _retryUnreached();
    return settled();
  }

  /// Syncs the feeds [ids], however lately they were, and then every other one
  /// if that's due; completes when nothing syncs any more.
  Future<void> bring(List<String> ids) {
    if (_life.isCancelled || !_listed) return Future.value();
    if (!_running) closeIdle(_mediaHttp);
    final known = [for (final f in _feeds) if (ids.contains(f.id)) f.id];
    _news.addAll(known);
    return _syncFirst(known);
  }

  /// Syncs the feeds [ids], and only once they're done every other one if that's
  /// due: iOS gives an app it woke half a minute, and going through a lot of
  /// shows would take all of it from what it woke for.
  Future<void> _syncFirst(List<String> ids) async {
    if (ids.isNotEmpty) {
      _syncFeeds(ids);
      await settled();
      // The time is over.
      if (_stopped) return;
    }
    if (!caughtUp && !_life.isCancelled) await syncAndWait();
  }

  /// Goes on with what the system did while the app was suspended or wasn't
  /// running, and syncs the rest if that's due; completes when nothing syncs any
  /// more.
  Future<void> carryOn() async {
    final journal = await _openJournal();
    if (_life.isCancelled || !_listed) return;
    final ids = {for (final h in journal.handOffs) _feedOf(h.key)};
    return _syncFirst([for (final f in _feeds) if (ids.contains(f.id)) f.id]);
  }

  /// The system is done with a part of [key], a [HandOff]: goes on with it,
  /// unless a pass is at it.
  Future<void> _goOn(String key) async {
    if (_bringing.containsKey(key)) return;
    final journal = await _openJournal();
    if (_life.isCancelled || _bringing.containsKey(key) || journal.handOff(key) == null) return;
    if (_feeds.any((f) => f.id == _feedOf(key))) _syncFeeds([_feedOf(key)]);
  }

  /// Whether a pass is under way.
  bool get syncing => _running;

  /// Once no pass is under way.
  Future<void> settled() {
    if (!_running) return Future.value();
    final passed = Completer<void>();
    _passed.add(passed);
    return passed.future;
  }

  /// Lets go of everything under way, as the system is about to suspend the
  /// app: its connections die meanwhile, and waiting on them would take up the
  /// next sync. That one goes on from the partial downloads, and is due at
  /// once ([catchUp]). Whether there was anything.
  bool stop() {
    if (!_running) return false;
    _stopped = true;
    _askedAt = null;
    _all = false;
    _some.clear();
    for (final token in [..._syncing.values]) {
      token.cancel();
    }
    return true;
  }

  /// Syncs the feeds [ids] now, or right after the current pass.
  void _syncFeeds(Iterable<String> ids) {
    _some.addAll(ids);
    if (_some.isNotEmpty) _kick();
  }

  /// Syncs the feed [id] over, now: how much of its show it keeps changed, so
  /// what was on its way may not belong there.
  void syncOver(String id) {
    _syncing[id]?.cancel();
    _syncFeeds([id]);
  }

  /// Starts a pass, or has the round running start what was asked for.
  void _kick() {
    if (_life.isCancelled) return;
    _stopped = false;
    if (_running) {
      _asked?.call();
      return;
    }
    unawaited(_pass());
  }

  /// Resolves the YouTube playlist or channel the listener follows, or the
  /// one video they share, with YouTube and puts it in their Cloud.
  Future<Feed> add(String input, CancellationToken token) async {
    final link = parseYouTubeLink(input);
    if (link == null) throw const FormatException('That isn’t a YouTube link.');
    final kind = switch (link.kind) {
      SourceKind.video => SourceRefKind.video,
      SourceKind.playlist => SourceRefKind.playlist,
      _ => SourceRefKind.channel,
    };
    final merged = _life.merge(token);
    final resolved = await (await _youtube.session(merged)).resolve(SourceRef(kind, link.id, link.url), merged);
    final Feed feed;
    try {
      feed = await _api
        .addFeed(body: NewFeed(
          source: Source(kind: link.kind, url: resolved.url),
          title: _clip(resolved.title, 500),
          imageUrl: resolved.artworkUrl,
          // A channel starts at its latest episodes, not years back.
          latest: kind == SourceRefKind.channel ? cloudLatest : null,
        ))
        .asCancellable(merged);
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    if (!_feeds.any((f) => f.id == feed.id)) updateFeeds([feed, ..._feeds]);
    return feed;
  }

  /// Adds the pasted video to [feed], a podcast of the listener's own:
  /// reads its details from YouTube and records the episode; in the Cloud,
  /// the next pass, started now, downloads and uploads its audio.
  Future<void> addVideo(Feed feed, String input, CancellationToken token) async {
    final link = parseYouTubeLink(input);
    if (link == null || link.kind != SourceKind.video) {
      throw const FormatException('That isn’t a YouTube video link.');
    }
    final merged = _life.merge(token);
    final (media, reason) = await (await _youtube.session(merged)).media(link.id, channel: false, token: merged);
    if (media == null) throw StateError(reason ?? 'YouTube didn’t play it.');
    final episode = await _addEpisode(
      feed,
      NewEpisode(
        sourceUrl: link.url,
        title: _clip(media.title, 500),
        description: _clip(media.description, 10000),
        publishedAt: media.publishedAt.toIso8601String(),
        durationSeconds: media.durationSeconds,
      ),
      merged,
      stop: false,
    );
    if (episode.uploadedAt != null) {
      onPublished?.call(feed.id);
    } else if (feed.inCloud) {
      // Waiting for room, it uploads once there is.
      await upload(feed, episode);
    }
  }

  /// Uploads the audio of [episode] of [feed], a podcast of the listener's
  /// own, from this device.
  Future<void> upload(Feed feed, Episode episode) async {
    (await _openJournal()).add(
      feed.id,
      (
        episodeId: episode.id,
        sourceUrl: episode.sourceUrl,
        title: episode.title,
        seconds: episode.durationSeconds,
      ),
    );
    _syncFeeds([feed.id]);
  }

  /// The episode [episodeId] of [feed] isn't to be uploaded any more.
  Future<void> forget(Feed feed, String episodeId) async => (await _openJournal()).drop(feed.id, episodeId);

  Future<void> close() async {
    _life.cancel();
    for (final passed in _passed) {
      passed.complete();
    }
    _passed.clear();
    _notify?.cancel();
    _saying?.cancel();
    _retrying?.timer.cancel();
    unawaited(_strays?.cancel());
    // Another account may sign in, whose feeds these aren't.
    unawaited(systemTransfers?.drop((_) => true).catchError((Object e) => _log.info('iOS keeps its transfers', e)));
    _journal?.close();
    _mediaHttp.close(force: true);
    _listeners.clear();
  }

  /// Coalesces progress into at most ten repaints a second.
  void _changed() {
    if (_notify != null || _life.isCancelled) return;
    _notify = Timer(const Duration(milliseconds: 100), () {
      _notify = null;
      if (_life.isCancelled) return;
      for (final listener in [..._listeners]) {
        listener();
      }
    });
  }

  Future<Journal> _openJournal() =>
    _opening ??= _support().then((support) => Journal.open(support, cloudPartials)).then((journal) => _journal = journal);

  Future<void> _pass() async {
    _running = true;
    try {
      await _tidy();
      while ((_all || _some.isNotEmpty) && !_life.isCancelled) {
        await _round();
        // The next round says, where there's no time left to.
        if (_life.isCancelled || _stopped) continue;
        await _sayChecked();
      }
    } finally {
      _running = false;
      _retryLater();
      for (final passed in _passed) {
        passed.complete();
      }
      _passed.clear();
    }
  }

  /// YouTube said what it has of [feed], and of each video it lacked, but
  /// [lacks]: says so in a moment, as a round may take minutes and iOS may stop
  /// it any time.
  void _answered(Feed feed, FeedSync status, [Set<String> lacks = const {}]) {
    if (lacks.isNotEmpty) {
      _unanswered[feed.id] = lacks;
      return;
    }
    _unanswered.remove(feed.id);
    if (status.checkedAt case final at?) _checked[feed.id] = at;
    _saying ??= Timer(const Duration(seconds: 3), () {
      _saying = null;
      if (!_life.isCancelled && !_stopped) unawaited(_sayChecked());
    });
  }

  /// YouTube said what it has of the video [key] of [feed].
  void _answeredOf(Feed feed, String key, FeedSync status) {
    final left = _unanswered[feed.id];
    if (left != null && left.remove(key) && left.isEmpty) _answered(feed, status);
  }

  Timer? _saying;

  Future<void> _sayChecked() async {
    _saying?.cancel();
    _saying = null;
    final checked = {..._checked};
    _checked.clear();
    await onChecked?.call(checked);
  }

  /// Deletes what this device downloaded for feeds that aren't in the Cloud
  /// any more, and what has waited too long ([_partialFor]), before a pass,
  /// while nothing downloads. Otherwise an upload that failed or that the
  /// plan refused, or a feed that left, keeps its audio here for good.
  Future<void> _tidy() async {
    if (!_listed) return;
    final ids = {for (final f in _feeds) f.id};
    try {
      final journal = await _openJournal();
      await journal.tidy((key) => ids.contains(_feedOf(key)), _partialFor);
      if (systemTransfers case final system?) {
        final kept = {for (final h in journal.handOffs) h.key};
        await system.drop((key) => !kept.contains(key));
      }
    } catch (e, stack) {
      // The pass goes on all the same.
      _log.warning('Couldn’t tidy the downloads', e, stack);
    }
  }

  /// The feeds the network failed.
  List<String> get _unreached => [
    for (final MapEntry(key: id, value: status) in _status.entries)
      if (status.phase == FeedPhase.failed && unreachable(status.error)) id,
  ];

  /// Syncs the feeds the network failed in a while.
  void _retryLater() {
    _retrying?.timer.cancel();
    _retrying = null;
    if (_life.isCancelled) return;
    if (_unreached.isEmpty) {
      _retryIn = _retries.$1;
      return;
    }
    _retrying = (timer: Timer(_retryIn, _retryUnreached), at: DateTime.now().add(_retryIn));
  }

  void _retryUnreached() {
    _retrying?.timer.cancel();
    _retrying = null;
    final next = _retryIn * 2;
    _retryIn = next > _retries.$2 ? _retries.$2 : next;
    _syncFeeds(_unreached);
  }

  /// The feeds [ids], in the order they take their turns: those with something
  /// new, those with a download to finish, then the ones YouTube was asked about
  /// longest ago. iOS may stop
  /// a sync after half a minute, and the same few would go first every time.
  List<Feed> _inTurn(Set<String> ids) {
    final unfinished = {for (final key in _journal?.unfinished ?? const <String>[]) _feedOf(key)};
    final order = [
      for (final (i, feed) in _feeds.indexed)
        if (ids.contains(feed.id))
          (
            feed: feed,
            i: i,
            first: _news.contains(feed.id) ? 0 : unfinished.contains(feed.id) ? 1 : 2,
            at: (_status[feed.id]?.checkedAt ?? DateTime.tryParse(feed.checkedAt ?? ''))?.millisecondsSinceEpoch ?? 0,
          ),
    ];
    order.sort((a, b) {
      if (a.first != b.first) return a.first - b.first;
      return a.at == b.at ? a.i - b.i : a.at.compareTo(b.at);
    });
    return [for (final o in order) o.feed];
  }

  /// Syncs the feeds asked for side by side, and each one asked for while it
  /// runs as soon as it is.
  /// One asked for again while it syncs goes once more after.
  Future<void> _round() async {
    final running = <String>{};
    final again = <String>{};
    // Stops them all when YouTube limits or bot-checks this session.
    final round = CancellationToken();
    YouTubeRefusal? limited;
    var woken = Completer<void>();
    void wake() {
      if (!woken.isCompleted) woken.complete();
    }

    Future<void> one(Feed feed) async {
      try {
        await _syncFeed(feed, round);
      } on YouTubeRefusal catch (e, stack) {
        if (!_stopsRound(e)) rethrow;
        if (limited == null) {
          limited = e;
          _log.warning('Sync stopped by YouTube', e, stack);
        }
        round.cancel();
      } finally {
        running.remove(feed.id);
        if (again.remove(feed.id) && !_stopped) {
          _some.add(feed.id);
        } else {
          _news.remove(feed.id);
        }
        wake();
      }
    }

    _asked = wake;
    try {
      while (!_life.isCancelled) {
        if (limited == null) {
          final asked = {if (_all) for (final f in _feeds) f.id, ..._some};
          _all = false;
          _some.clear();
          for (final feed in _inTurn(asked)) {
            if (!running.add(feed.id)) {
              again.add(feed.id);
              continue;
            }
            unawaited(one(feed));
          }
        }
        if (running.isEmpty) break;
        await woken.future;
        woken = Completer<void>();
      }
    } finally {
      _asked = null;
    }

    if (limited case final e?) {
      // Nothing more will work this session: the rest waits.
      for (final feed in _feeds) {
        final status = _status[feed.id] ??= FeedSync();
        if (status.phase != FeedPhase.upToDate) {
          status
            ..phase = FeedPhase.failed
            ..error = e;
        }
      }
      _changed();
      // Bot checks already renewed the session (youtube.dart's _renewEvery
      // cooldown); only a rate limit needs a fresh runtime next pass.
      if (e is RateLimited) await _youtube.restart();
    }
  }

  /// What [feed]'s RSS lists, from its bucket; nothing for a feed without
  /// one, which has no live episode. A video in the Cloud alone, shared, is
  /// an episode and no show, with no RSS: it is live once the feed says so.
  Future<_Live> _liveOf(Feed feed, CancellationToken token) async {
    if (feed.source case Source(kind: SourceKind.video, url: final video)) {
      return {if ((feed.episodeCount ?? 0) > 0) canonicalSourceUrl(video): (sourceUrl: video, number: null)};
    }
    final url = feed.rssUrl;
    if (url == null) return const {};
    final known = switch (_rss[feed.id]) {
      final k? when k.url == url => k,
      _ => null,
    };
    final FeedFetch fetch;
    try {
      fetch = await _retry(
        () => fetchFeed(_mediaHttp, Uri.parse(url), token, etag: known?.etag, lastModified: known?.lastModified),
        token,
      );
    } on FeedStatus catch (e) {
      // Its last episode was removed, and the RSS with it.
      if (e.statusCode == HttpStatus.notFound || e.statusCode == HttpStatus.gone) return const {};
      rethrow;
    }
    if (fetch.feed == null && known != null) return known.live;
    final live = {
      for (final e in fetch.feed?.episodes ?? const <ParsedEpisode>[])
        if (e.link case final link?) canonicalSourceUrl(link): (sourceUrl: link, number: e.number),
    };
    _rss[feed.id] = (url: url, etag: fetch.etag, lastModified: fetch.lastModified, live: live);
    return live;
  }

  Future<void> _syncFeed(Feed feed, CancellationToken round) async {
    final status = _status[feed.id] ??= FeedSync();
    // null for a podcast of the listener's own.
    final source = switch (feed.source) {
      final s? => SourceRef.parse(s.kind.value, s.url),
      null => null,
    };
    if (feed.source != null && source == null) return;
    final alone = _syncing[feed.id] = CancellationToken();
    _brought.removeWhere((key) => _feedOf(key) == feed.id);
    _unanswered.remove(feed.id);
    // What the system has of it goes on beside, whatever YouTube says: that takes
    // nothing of it, nor waits for its turn there.
    var handed = const <_Upload>[];
    final channel = source?.kind == SourceRefKind.channel;
    try {
      final token = _life.merge(round).merge(alone);
      final journal = await _openJournal();
      handed = [
        for (final h in journal.handOffs)
          if (_feedOf(h.key) == feed.id)
            if (parseYouTubeLink(h.key.substring(feed.id.length + 1)) case final link?)
              (video: Video(id: link.id, title: h.title), number: null, episodeId: null),
      ];
      for (final video in handed) {
        _transferVideo(feed, channel, video, journal, status, _life.merge(alone)).ignore();
      }
      void scanning() {
        status
          ..phase = FeedPhase.scanning
          ..error = null
          ..added = 0
          ..skipped = 0
          ..failed = 0
          ..waiting = 0
          ..queued = 0;
        _changed();
      }

      // How it looks before it's gone through: what's added meanwhile makes it
      // look otherwise next time.
      final look = source == null || source.kind == SourceRefKind.video
        ? null
        : await _looks.use(token, () {
            scanning();
            return _retry(() => _look(feed, source, journal, status, token), token, attempts: _scanAttempts);
          });
      final List<_Upload> lacks;
      if (look != null && !_news.contains(feed.id) && _looksSame(journal, feed, look)) {
        status.checkedAt = DateTime.now();
        lacks = const [];
      } else {
        lacks = await _scans.use(token, () {
          scanning();
          return _retry(
            () => source == null ? _ownLacks(feed, journal, status, token) : _lacks(feed, source, journal, status, look, token),
            token,
            attempts: _scanAttempts,
          );
        });
      }
      if (source != null) {
        // One the system has, or had since the sync began, is an episode already.
        final keys = {for (final a in lacks) _key(feed, youTubeVideoUrl(a.video.id))};
        _answered(feed, status, {for (final key in keys) if (!_brought.contains(key) && journal.handOff(key) == null) key});
      }
      final ids = {for (final a in lacks) a.video.id};
      final additions = [
        ...lacks,
        for (final h in handed)
          if (!ids.contains(h.video.id) && _bringing.containsKey(_key(feed, youTubeVideoUrl(h.video.id)))) h,
      ];
      // With nothing to bring up, YouTube isn't asked again.
      if (additions.isEmpty) {
        status.phase = FeedPhase.upToDate;
        return;
      }
      await _transfer(feed, channel, additions, journal, status, token);
    } on CancelledException {
      status
        ..phase = FeedPhase.waiting
        ..queued = 0;
      return;
    } catch (e, stack) {
      if (_stopsRound(e)) rethrow;
      _log.warning('Syncing feed ${feed.id} failed', e, stack);
      status
        ..phase = FeedPhase.failed
        ..error = e;
    } finally {
      await Future.wait([
        for (final h in handed) ?_bringing[_key(feed, youTubeVideoUrl(h.video.id))]?.catchError((_) {}),
      ]);
      if (identical(_syncing[feed.id], alone)) _syncing.remove(feed.id);
      _changed();
    }
  }

  /// How [feed] looks at a glance: its show on YouTube, its RSS, and how much
  /// of the show it takes. Null when there's no telling, or it isn't to be
  /// trusted: the whole show is gone through then.
  Future<String?> _look(Feed feed, SourceRef source, Journal journal, FeedSync status, CancellationToken token) async {
    final String? shown;
    final _Live live;
    try {
      (shown, live) = await (
        (() async => (await _youtube.session(token)).look(source, token))(),
        _liveOf(feed, token),
      ).wait;
    } on ParallelWaitError<(String?, _Live?), (AsyncError?, AsyncError?)> catch (e) {
      final failed = [?e.errors.$1, ?e.errors.$2];
      for (final f in failed) {
        if (f.error is CancelledException || _stopsRound(f.error) || unreachable(f.error)) Error.throwWithStackTrace(f.error, f.stackTrace);
      }
      _log.warning('Couldn’t look at feed ${feed.id}', failed.first.error, failed.first.stackTrace);
      return null;
    }
    if (shown == null) return null;
    status.episodes = live.length;
    final urls = live.entries.map((e) => '${e.key} ${e.value.number}').toList()..sort();
    // One skipped for a day is asked about again once that's over.
    final skips = journal.skips(feed.id, _skipMemory, (reason) => reason.startsWith(_beforeStart));
    return '${sha256.convert(utf8.encode(jsonEncode([shown, urls, feed.keep, feed.latest, feed.startsAfter, skips])))}';
  }

  /// Whether [feed] still looks as it did when it last had nothing to bring
  /// up, and that wasn't long ago ([_lookFor]).
  static bool _looksSame(Journal journal, Feed feed, String look) {
    final last = journal.look(feed.id);
    if (last == null || last.seen != look) return false;
    final spread = _lookFor * (feed.id.codeUnits.fold(0, (a, b) => (a * 31 + b) % 1000) / 2000);
    final since = DateTime.now().difference(last.at);
    return !since.isNegative && since < _lookFor + spread;
  }

  /// What [feed], of the YouTube playlist or channel [source], lacks, once it
  /// has let go of the videos [source] no longer has, and numbered the rest as
  /// [source] does. With nothing to bring up, it's not gone through again
  /// while it looks as it did before ([look]).
  Future<List<_Upload>> _lacks(
    Feed feed,
    SourceRef source,
    Journal journal,
    FeedSync status,
    String? look,
    CancellationToken token,
  ) async {
    final youtube = await _youtube.session(token);
    final live = await _liveOf(feed, token);
    final snapshot = await youtube.snapshot(
      source,
      token,
      // Newest first: thousands of videos take as long as iOS gives an app it
      // woke. A playlist's order is its owner's.
      enough: source.kind == SourceRefKind.channel ? (read) => _enough(feed, live, journal, read) : null,
    );
    status.checkedAt = DateTime.now();
    // Episodes match by source URL, whatever the source.
    final present = {for (final v in snapshot.videos) youTubeVideoUrl(v.id)};

    if (snapshot.canRemove) {
      for (final MapEntry(key: url, value: episode) in live.entries) {
        if (present.contains(url)) continue;
        await _retry(() => _api.deleteEpisode(feedId: feed.id, episodeId: episodeIdOf(episode.sourceUrl)).asCancellable(token), token);
        await journal.forget(_key(feed, url));
      }
    }

    // A playlist's episodes are numbered in its order, so its RSS, a
    // serial show, lists them as the playlist does; reordered, again.
    final numbers = <String, int>{
      if (source.kind == SourceRefKind.playlist)
        for (final (i, v) in snapshot.videos.indexed) youTubeVideoUrl(v.id): i + 1,
    };
    if (live.entries.any((e) => numbers.containsKey(e.key) && numbers[e.key] != e.value.number)) {
      await _retry(
        () => _api.numberEpisodes(feedId: feed.id, body: EpisodeNumbers(sourceUrls: [...numbers.keys])).asCancellable(token),
        token,
      );
    }

    status.episodes = live.keys.where((url) => !snapshot.canRemove || present.contains(url)).length;
    String? skipped(String id) => journal.skipped(_key(feed, youTubeVideoUrl(id)), _skipMemory);
    bool wanted(String id) {
      if (live.containsKey(youTubeVideoUrl(id))) return false;
      return switch (skipped(id)) {
        null => true,
        final why when why == _tooOld(feed) => feed.startsAfter == null && feed.latest == null,
        final why => why.startsWith(_beforeStart),
      };
    }

    // One YouTube doesn't play is none of the latest a show keeps: the next
    // older one is.
    final videos = feed.keep == null
      ? snapshot.videos
      : [
          for (final v in snapshot.videos)
            if (live.containsKey(youTubeVideoUrl(v.id)) || (skipped(v.id)?.startsWith(_beforeStart) ?? true)) v,
        ];

    // Of a channel, no Shorts; the ones its feed has from before stay.
    final start = DateTime.tryParse(feed.startsAfter ?? '');
    final afterStart = start == null
      ? null
      : {
          for (final v in videos)
            if (v.published == null || v.published!.at.add(v.published!.within).isAfter(start)) v.id,
        };
    final shorts = source.kind == SourceRefKind.channel
      ? await youtube.shortsAmong(
          source.id,
          videos,
          known: (id) => !wanted(id) || (afterStart != null && !afterStart.contains(id)),
          first: start == null ? feed.latest : feed.keep,
          token: token,
        )
      : const <String>{};
    final listed = [
      for (final video in videos)
        // Live, it comes once it has ended; with no title, once it's out:
        // not a day after, as a skipped one would.
        if (video.live == null && video.title != null && !shorts.contains(video.id)) video,
    ];
    final lacks = [
      for (final video in _inCloud(feed, listed))
        if (wanted(video.id)) (video: video, number: numbers[youTubeVideoUrl(video.id)], episodeId: null),
    ];
    // One still to come out past the first few, which are all a glance shows,
    // would come out unseen.
    final toCome = snapshot.videos.skip(_glance).any((v) => v.live != null || v.title == null);
    if (look != null && lacks.isEmpty && !toCome) journal.saveLook(feed.id, look);
    return lacks;
  }

  /// Whether [read], a channel's newest uploads, has all that [feed] takes of
  /// it, whatever comes after. With one of its [live] episodes not among them
  /// there's no telling: only the whole channel says it's gone.
  bool _enough(Feed feed, _Live live, Journal journal, List<Video> read) {
    final urls = {for (final v in read) youTubeVideoUrl(v.id)};
    if (read.isEmpty || !live.keys.every(urls.contains)) return false;
    final start = DateTime.tryParse(feed.startsAfter ?? '');
    if (start != null) {
      if (read.last.published case final last? when !last.at.add(last.within).isAfter(start)) return true;
    }
    final few = start == null ? feed.latest : feed.keep;
    if (few == null) return false;
    // Those it takes for sure: none that may be a Short, or is yet to come.
    final sure = read.where((v) =>
      v.live == null &&
      v.title != null &&
      (v.durationSeconds ?? 0) > YouTube.longestShort &&
      (live.containsKey(youTubeVideoUrl(v.id)) || journal.skipped(_key(feed, youTubeVideoUrl(v.id)), _skipMemory) == null));
    return sure.length >= few;
  }

  /// Of [listed], a show's videos as YouTube lists them, the ones the
  /// listener's Cloud has it from: after its start, as near as the listing
  /// dates them, or its latest few until it has a start. Of a show that keeps
  /// only its latest, as many. All of a show they took whole.
  List<Video> _inCloud(Feed feed, List<Video> listed) {
    // A playlist lists in an order of its own, a channel newest first.
    final videos = feed.keep != null && feed.source?.kind == SourceKind.playlist ? _newestFirst(listed) : listed;
    final start = DateTime.tryParse(feed.startsAfter ?? '');
    final after = start == null
      ? videos
      : [
          for (final video in videos)
            // Undated, or as likely after it as not, the backend says.
            if (video.published == null || video.published!.at.add(video.published!.within).isAfter(start)) video,
        ];
    return switch (start == null ? feed.latest : feed.keep) {
      final latest? => after.take(latest).toList(),
      null => after,
    };
  }

  /// [listed], a playlist's videos, by when each came out, as near as the
  /// listing says. It says the same of many (`9mo ago`): those go the way the
  /// rest of the playlist runs, from its end if it adds new ones there. The
  /// undated go last.
  List<Video> _newestFirst(List<Video> listed) {
    final order = [
      for (final (i, video) in listed.indexed) (at: video.published?.at.millisecondsSinceEpoch ?? 0, i: i, video: video),
    ];
    final dated = [for (final o in order) if (o.at > 0) o.at];
    var rising = 0;
    for (var i = 1; i < dated.length; i++) {
      rising += dated[i].compareTo(dated[i - 1]);
    }
    order.sort((a, b) {
      if (a.at != b.at) return b.at.compareTo(a.at);
      return rising > 0 ? b.i.compareTo(a.i) : a.i.compareTo(b.i);
    });
    return [for (final o in order) o.video];
  }

  /// What the listener added here to [feed], a podcast of their own, and
  /// isn't in its RSS yet: what this device uploads. With nothing to upload,
  /// nothing is asked.
  Future<List<_Upload>> _ownLacks(Feed feed, Journal journal, FeedSync status, CancellationToken token) async {
    status.episodes = feed.episodeCount ?? 0;
    var here = journal.additions(feed.id);
    if (here.isNotEmpty) {
      final live = await _liveOf(feed, token);
      for (final a in here) {
        if (live.containsKey(canonicalSourceUrl(a.sourceUrl))) journal.drop(feed.id, a.episodeId);
      }
      here = journal.additions(feed.id);
    }
    final additions = <_Upload>[];
    for (final a in here) {
      final link = parseYouTubeLink(a.sourceUrl);
      if (link == null || journal.skipped(_key(feed, a.sourceUrl), _skipMemory) != null) continue;
      additions.add((video: Video(id: link.id, title: a.title, durationSeconds: a.seconds), number: null, episodeId: a.episodeId));
    }
    return additions;
  }

  /// Brings [additions] up, newest first, as the source lists them; a few at
  /// a time, each downloaded and uploaded in turn with the other feeds'.
  Future<void> _transfer(
    Feed feed,
    bool channel,
    List<_Upload> additions,
    Journal journal,
    FeedSync status,
    CancellationToken token,
  ) async {
    status
      ..phase = additions.isEmpty ? FeedPhase.upToDate : FeedPhase.syncing
      ..queued = additions.length;
    _changed();

    var next = 0;
    final batch = CancellationToken();
    final work = token.merge(batch);
    ({YouTubeRefusal error, StackTrace stack})? limited;
    PlanLimit? stopped;
    // The rest are older than one from before the show's start.
    var past = false;
    // The feed left the listener's Cloud elsewhere: none of the rest has
    // anywhere to go.
    var gone = false;
    Future<void> worker() async {
      while (next < additions.length && limited == null && stopped == null && !past && !gone) {
        try {
          await _transferVideo(feed, channel, additions[next++], journal, status, work);
        } on _BeforeStart {
          // A playlist dates its videos too roughly to say so of the rest.
          past = channel;
        } on _FeedGone {
          gone = true;
        } on PlanLimit catch (e) {
          stopped = e;
        } on CancelledException {
          if (limited != null && !token.isCancelled) return;
          rethrow;
        } catch (e, stack) {
          if (_stopsRound(e)) {
            limited ??= (error: e as YouTubeRefusal, stack: stack);
            batch.cancel();
          } else {
            _log.warning('Syncing video for feed ${feed.id} failed', e, stack);
            status.failed++;
            status.error = e;
          }
        }
        status.queued--;
        _changed();
      }
    }

    await Future.wait([for (var i = 0; i < _videoWorkers; i++) worker()]);
    if (limited case (:final error, :final stack)) Error.throwWithStackTrace(error, stack);
    if (gone) {
      // Not a failure, so nothing tries it again; the list this device has
      // is out of date, and the one asked for now drops the feed
      // ([updateFeeds]).
      _log.info('Feed ${feed.id} is no longer in the Cloud: its sync stops');
      status
        ..phase = FeedPhase.upToDate
        ..error = null
        ..queued = 0
        ..videos.clear();
      onGone?.call(feed.id);
      return;
    }
    if (past) status.queued = 0;
    // None of the rest is theirs now, or has room.
    if ((past || stopped != null) && feed.source != null) _answered(feed, status);
    if (stopped case final PlanLimit e) {
      status
        ..failed += 1
        ..error = e
        ..waiting = additions.length - status.added - status.skipped
        ..queued = 0;
    }
    status.phase = status.failed > 0 ? FeedPhase.failed : FeedPhase.upToDate;
    status.videos.clear();
  }

  /// Brings the video [addition] of [feed] up, or waits for it if it's on its
  /// way already.
  Future<void> _transferVideo(
    Feed feed,
    bool channel,
    _Upload addition,
    Journal journal,
    FeedSync status,
    CancellationToken token,
  ) {
    final key = _key(feed, youTubeVideoUrl(addition.video.id));
    if (_brought.contains(key)) return Future.value();
    return _bringing[key] ??= _bringUp(feed, channel, addition, journal, status, token).whenComplete(() {
      _bringing.remove(key);
    });
  }

  Future<void> _bringUp(
    Feed feed,
    bool channel,
    _Upload addition,
    Journal journal,
    FeedSync status,
    CancellationToken token,
  ) async {
    final video = addition.video;
    final url = youTubeVideoUrl(video.id);
    final key = _key(feed, url);
    final progress = status.videos[url] = VideoSync(video.title ?? video.id);
    void show(String stage, [int done = 0, int total = 0]) {
      progress
        ..stage = stage
        ..fraction = total > 0 ? done / total : null;
      _changed();
    }

    try {
      // Its turn at the downloads and uploads, which all the feeds take in the
      // order they ask.
      Future<void> turn(Future<void> Function() action) {
        show('Waiting to download');
        return _transfers.use(token, action);
      }

      final system = systemTransfers;
      Future<void> bring() async {
        // What the system went on with needs nothing more of YouTube.
        final handed = system == null ? null : journal.handOff(key);
        final _Found found;
        if (handed != null) {
          found = (media: null, episodeId: handed.episodeId, live: false);
        } else {
          show('Looking up');
          final _Found? looked;
          try {
            looked = await _asks.use(token, () => _lookUp(feed, channel, addition, journal, token));
          } on _BeforeStart {
            _answeredOf(feed, key, status);
            rethrow;
          }
          _answeredOf(feed, key, status);
          if (looked == null) {
            status.skipped++;
            return;
          }
          found = looked;
        }
        var removed = false;
        Future<PresignedUpload?> presign(NewUpload request) async {
          try {
            return await _api.createUpload(feedId: feed.id, episodeId: found.episodeId, body: request);
          } on ApiStatusException catch (e) {
            // 409: another device's upload landed first, and the episode is live.
            if (e.statusCode == HttpStatus.conflict) return null;
            // 404: the listener removed it meanwhile, or no longer keeps it.
            if (e.statusCode == HttpStatus.notFound) {
              removed = true;
              return null;
            }
            throw PlanLimit.of(e) ?? e;
          }
        }

        Future<Episode?> complete() async {
          try {
            return await _api.completeEpisode(feedId: feed.id, episodeId: found.episodeId);
          } on ApiStatusException catch (e) {
            if (e.statusCode == HttpStatus.notFound) {
              removed = true;
              return null;
            }
            throw PlanLimit.of(e) ?? e;
          }
        }

        // Someone's feed has this video's audio already: live with nothing to download.
        if (!found.live) {
          if (system != null) {
            await _bySystem(system, channel, video.id, key, journal, handed, found, presign, complete, show, token);
          } else {
            await turn(() async {
              final media = found.media!;
              final youtube = await _youtube.session(token);
              // Only an M4A gets them: WebM is uploaded as it is.
              final chapters = media.contentType == 'audio/mp4' ? await _chapters(youtube, video.id, token) : const <Chapter>[];
              File file;
              while (true) {
                try {
                  file = await download(_mediaHttp, journal, key, media.audio, (d, t) => show('Downloading', d, t), token);
                  break;
                } on MediaUnavailable {
                  if (!await youtube.fallback(media, token)) rethrow;
                }
              }

              // A regular M4A rather than YouTube's fragments, which AVPlayer (and
              // so Apple Podcasts) plays at twice the length, with the video's
              // chapters baked in for every podcast app (faststart.dart). Never
              // the fragments instead: what lands first stays, for everyone.
              show('Preparing');
              final rewritten = media.contentType == 'audio/mp4' ? await faststart(file, token, chapters: chapters) : null;
              try {
                show('Uploading');
                await uploadThrough(
                  _mediaHttp,
                  await UploadFile.audio(rewritten ?? file, media.contentType),
                  presign: presign,
                  complete: complete,
                  progress: (d, t) => show('Uploading', d, t),
                  token: token,
                );
              } finally {
                if (rewritten != null) await deleteIfThere(rewritten);
              }
            });
          }
        }
        await journal.forget(key);
        journal.drop(feed.id, found.episodeId);
        _brought.add(key);
        if (removed) {
          status.skipped++;
          return;
        }
        status.added++;
        status.episodes++;
        onPublished?.call(feed.id);
      }

      // The system's come at their own pace, over many passes: a video isn't
      // looked up before its turn, or each pass would ask YouTube of them all.
      await _retry(() => system == null ? bring() : turn(bring), token);
    } finally {
      status.videos.remove(url);
      _changed();
    }
  }

  /// What YouTube has of the video [addition], and its episode in [feed], added
  /// if it wasn't. Null for one to leave out, for now or for a day.
  Future<_Found?> _lookUp(Feed feed, bool channel, _Upload addition, Journal journal, CancellationToken token) async {
    final video = addition.video;
    final key = _key(feed, youTubeVideoUrl(video.id));
    final (media, reason) = await (await _youtube.session(token)).media(video.id, channel: channel, token: token);
    if (media == null) {
      // One YouTube is still processing is asked about again next pass.
      if (reason != processingReason) journal.skip(key, reason!);
      return null;
    }

    // One of a podcast of the listener's own is in the feed from when they
    // added it, unless they removed it since.
    if (addition.episodeId case final id?) return (media: media, episodeId: id, live: false);
    final Episode episode;
    try {
      episode = await _addEpisode(
        feed,
        NewEpisode(
          sourceUrl: youTubeVideoUrl(video.id),
          title: _clip(media.title, 500),
          description: _clip(media.description, 10000),
          publishedAt: media.publishedAt.toIso8601String(),
          durationSeconds: media.durationSeconds,
          number: addition.number,
        ),
        token,
      );
    } on ApiStatusException catch (e) {
      // 404: the feed left the listener's Cloud meanwhile, on another device,
      // and so has every video after this one.
      if (e.statusCode == HttpStatus.notFound) throw const _FeedGone();
      rethrow;
    }
    // Not asked again for a day, nor are the older ones after it.
    if (episode.beforeStart == true) {
      journal.skip(key, _tooOld(feed));
      throw const _BeforeStart();
    }
    return (media: media, episodeId: episode.id, live: episode.uploadedAt != null);
  }

  /// Brings the video [id], [key], up by the system, which goes on with the app
  /// suspended or not running: from where [handed] left it, or as just [found].
  /// An address the media servers refuse, hours old or got on another network,
  /// is asked for again.
  Future<void> _bySystem(
    SystemTransfers system,
    bool channel,
    String id,
    String key,
    Journal journal,
    HandOff? handed,
    _Found found,
    Future<PresignedUpload?> Function(NewUpload) presign,
    Future<Episode?> Function() complete,
    void Function(String stage, [int done, int total]) show,
    CancellationToken token,
  ) async {
    var from = handed;
    var media = found.media;
    List<Chapter>? chapters;
    while (true) {
      try {
        if (from == null) {
          if (media == null) {
            show('Looking up');
            final String? reason;
            (media, reason) = await (await _youtube.session(token)).media(id, channel: channel, token: token);
            if (media == null) throw VideoUnavailable(reason!);
          }
          // Only an M4A gets them: WebM is uploaded as it is.
          chapters ??= media.contentType == 'audio/mp4' ? await _chapters(await _youtube.session(token), id, token) : const [];
          from = await _handOver(journal, key, found.episodeId, media, chapters, token);
        }
        await _carry(system, journal, from, presign, complete, show, token, resumed: identical(from, handed));
        return;
      } on MediaUnavailable {
        from = null;
        await system.drop((k) => k == key);
        journal.unhand(key);
        if (media != null && !await (await _youtube.session(token)).fallback(media, token)) rethrow;
      }
    }
  }

  /// Begins the download of [media] as [key], and notes all it takes to go on
  /// with it. What's there of the same rendition stays.
  Future<HandOff> _handOver(
    Journal journal,
    String key,
    String episodeId,
    Media media,
    List<Chapter> chapters,
    CancellationToken token,
  ) async {
    final link = linkOf(media.audio);
    final (total, validator) = await probe(_mediaHttp, link, token);
    // iOS would hear of it with the app suspended, and nobody to ask for another.
    await probeEnd(_mediaHttp, link, total, token);
    final identity = identityOf(media.audio, total, validator);
    await journal.begin(key, identity);
    journal.hand((
      key: key,
      episodeId: episodeId,
      title: media.title,
      contentType: media.contentType,
      url: link.url,
      userAgent: link.userAgent,
      identity: identity,
      total: total,
      validator: validator,
      chapters: chapters,
      ready: false,
      upload: null,
    ));
    return journal.handOff(key)!;
  }

  /// Downloads [handed], rewrites it as [_bringUp] does, and uploads it, each
  /// from where it was.
  Future<void> _carry(
    SystemTransfers system,
    Journal journal,
    HandOff handed,
    Future<PresignedUpload?> Function(NewUpload) presign,
    Future<Episode?> Function() complete,
    void Function(String stage, [int done, int total]) show,
    CancellationToken token, {
    required bool resumed,
  }) async {
    final HandOff(:key, :contentType) = handed;
    final file = journal.file(key);
    final whole = contentType == 'audio/mp4' ? rewriteOf(file) : file;
    var upload = handed.upload;
    // The system may have emptied the caches it was in.
    if (!handed.ready || !await whole.exists()) {
      if (handed.ready) {
        await system.drop((k) => k == key);
        journal.unready(key);
        upload = null;
      }
      show('Downloading');
      await downloadBySystem(system, _mediaHttp, journal, handed, (d, t) => show('Downloading', d, t), token, resumed: resumed);
      show('Preparing');
      if (whole.path != file.path) await faststart(file, token, chapters: handed.chapters);
      journal.ready(key);
    }
    show('Uploading');
    final audio = await UploadFile.audio(whole, contentType);
    await uploadBySystem(
      system,
      _mediaHttp,
      key,
      audio,
      put: upload == null ? null : PresignedUpload.fromJson(upload),
      presign: () => presign(audio.request),
      asked: (put) => journal.sendTo(key, put.toJson()),
      complete: () async {
        try {
          await complete();
          return true;
        } on ApiStatusException catch (e) {
          // None landed.
          if (e.statusCode == HttpStatus.badRequest) return false;
          rethrow;
        }
      },
      progress: (d, t) => show('Uploading', d, t),
      token: token,
    );
  }

  /// The chapters of the video [id], for its upload: asked of YouTube only
  /// for audio no one has uploaded, since the upload carries them from then
  /// on. None when YouTube doesn't answer for them; a network failure is
  /// tried again with the rest of the video.
  Future<List<Chapter>> _chapters(YouTube youtube, String id, CancellationToken token) async {
    try {
      return await youtube.chapters(id, token) ?? const [];
    } on CancelledException {
      rethrow;
    } catch (e, stack) {
      if (unreachable(e)) rethrow;
      _log.warning('Uploading $id without chapters', e, stack);
      return const [];
    }
  }

  /// Adds the episode [body] to [feed], or refreshes the one it has. In the
  /// Cloud, one the listener's storage has no room for stops the feed
  /// ([PlanLimit]) until there is, unless told not to [stop].
  Future<Episode> _addEpisode(Feed feed, NewEpisode body, CancellationToken token, {bool stop = true}) async {
    final Episode episode;
    try {
      episode = await _api.createEpisode(feedId: feed.id, body: body).asCancellable(token);
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    if (episode.beforeStart == true) return episode;
    if (episode.waiting == true && feed.inCloud && stop) throw PlanLimit.of(const ApiStatusException(507))!;
    return episode;
  }

  /// Runs [action] up to five times while it fails in a way worth retrying.
  Future<T> _retry<T>(Future<T> Function() action, CancellationToken token, {int attempts = _attempts}) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await action();
      } catch (e) {
        if (attempt == attempts || !_retryable(e) || token.isCancelled) rethrow;
        await Future<void>.delayed(Duration(seconds: 1 << (attempt - 1))).asCancellable(token);
      }
    }
  }
}

/// What the journal remembers of the episode of [feed] made from [sourceUrl].
String _key(Feed feed, String sourceUrl) => '${feed.id}/$sourceUrl';

/// The id of the feed a [_key] is of.
String _feedOf(String key) => key.split('/').first;

String _clip(String text, int max) => text.length <= max ? text : text.substring(0, max);

bool _stopsRound(Object e) => e is RateLimited || (e is SignInRequired && e.botCheck);

bool _retryable(Object e) => switch (e) {
  _ when unreachable(e) => true,
  TransferStatusException(:final statusCode) || ApiStatusException(:final statusCode) || FeedStatus(:final statusCode) => statusCode >= 500,
  _ => false,
};
