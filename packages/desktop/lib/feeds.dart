// The signed-in listener's feeds and their sync with YouTube (sync.dart):
// their podcasts of their own, in the Cloud or not, and the YouTube
// playlists and channels in their Cloud; put in and taken out of the Cloud,
// and those in it kept in step with YouTube. A video they shared is a feed
// too, in their Cloud alone to play on its page: an episode and never a
// show, so the backend is told this app keeps those apart (`shared`), where
// one from before is answered such a feed only until its audio is up. Follows
// the Account (account.dart): syncs while someone is signed in, stops and
// forgets the feeds when they sign out. Whoever asks the backend hands the
// list over ([Feeds.take]): the window's sync (backend_sync.dart), and each
// round of the YouTube sync, which says when it checked what (reportChecked)
// and hears of feeds added elsewhere in the answer. The list is kept on this
// device, so a round starts from it without asking, with no window and
// offline. A podcast of the listener's own also takes artwork they pick
// (artwork.dart), uploaded like every file (uploads.dart). One per process;
// the window and the tray show it, the schedule (schedule.dart) syncs it. No
// widgets here.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'account.dart';
import 'artwork.dart';
import 'backend/api.dart';
import 'net.dart';
import 'sync.dart';
import 'transfer.dart' show Journal;
import 'uploads.dart';
import 'youtube.dart';

final _log = Logger('feeds');

const _addTimeout = Duration(minutes: 2);

/// A list this old may lack the RSS of a feed that had none.
const _listFresh = Duration(minutes: 5);

final class Feeds extends ChangeNotifier {
  Feeds(this._account, this._youtube) {
    _account.addListener(_follow);
    _follow();
    // Signed in or not (transfer.dart).
    unawaited(
      getApplicationSupportDirectory()
        .then((support) => Journal.partials(support, cloudPartials))
        .then((_) {}, onError: (Object e) => _log.warning('Couldn’t move the partial downloads', e)),
    );
  }

  final Account _account;
  final YouTubeService _youtube;
  final _life = CancellationToken();

  /// Artwork uploads; audio goes through the sync's own.
  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 30);

  List<Feed> feeds = const [];

  /// Those in the listener's Cloud: what the sync uploads.
  List<Feed> get cloud => [for (final f in feeds) if (f.inCloud) f];

  /// Why there is no list to show, until there is.
  Object? feedsError;

  /// The backend answered the list since signing in; until then it is what
  /// this device kept ([known]), or nothing.
  bool loaded = false;
  bool _restored = false;
  bool get known => loaded || _restored;

  bool get signedIn => _account.user != null;

  /// The list is on its way, with none to show yet.
  bool get loading => _sync != null && !known && feedsError == null;

  /// The feeds added or removed here so far. A list the backend was asked for
  /// before the last of them is out of date.
  int edits = 0;

  /// Has the window's sync ask the backend, now or in a moment
  /// (backend_sync.dart); null where there is none, as in a job with no
  /// window.
  Future<void> Function()? ask;
  void Function()? askSoon;

  /// Called when an episode goes into one of the listener's RSS feeds from
  /// this device, in front or not: its use is counted (analytics.dart).
  void Function()? published;

  /// Runs while someone is signed in.
  SyncEngine? _sync;

  /// What the sync is doing with [feed].
  FeedSync? statusOf(Feed feed) => _sync?.statusOf(feed.id);

  CancellationToken _timeout() => _life.merge(_account.timeout());

  /// The plan the feeds were last synced under.
  (Plan, int?)? _plan;
  static (Plan, int?) _planOf(User user) => (user.plan, user.storageLimitBytes);

  /// Starts syncing on sign-in, stops and forgets on sign-out.
  void _follow() {
    final signedIn = _account.user != null;
    if (signedIn && _sync == null) {
      _sync = SyncEngine(_account.api, _youtube, getApplicationSupportDirectory)
        ..addListener(notifyListeners)
        ..onPublished = ((_) {
          askSoon?.call();
          published?.call();
        })
        // A feed the API no longer has: the list as it is now drops it.
        ..onGone = ((_) => unawaited(_report(const {})))
        ..onChecked = _report;
      _restoring = _restore(_account.user!.id);
    } else if (signedIn && _plan != _planOf(_account.user!)) {
      // Bought, changed or lost a plan: free feeds stop expiring, and what
      // the old plan refused goes again.
      _sync?.syncNow();
    } else if (!signedIn && _sync != null) {
      _closed = _sync!.close();
      _sync = null;
      feeds = const [];
      feedsError = null;
      loaded = _restored = _failedAlready = false;
      unawaited(_keep());
    }
    _plan = switch (_account.user) {
      final user? => _planOf(user),
      null => null,
    };
    // The summary reads the account too.
    notifyListeners();
  }

  /// The last sync's closing, since it stopped on sign-out.
  Future<void> _closed = Future.value();

  /// Signed out, or the account deleted: once its sync has stopped, forgets
  /// what it kept on this device, its journal and the partial downloads
  /// waiting to upload (sync.dart).
  Future<void> forget() async {
    if (_account.user != null) return;
    await _closed;
    final support = await getApplicationSupportDirectory();
    for (final name in [_keptName, 'sync.sqlite', 'sync.sqlite-wal', 'sync.sqlite-shm', 'downloads']) {
      final entity = FileSystemEntity.typeSync('${support.path}/$name') == FileSystemEntityType.directory
        ? Directory('${support.path}/$name')
        : File('${support.path}/$name');
      try {
        if (await entity.exists()) await entity.delete(recursive: true);
      } on FileSystemException catch (e) {
        _log.warning('Couldn’t delete $name', e);
      }
    }
    try {
      await (await Journal.partials(support, cloudPartials)).delete(recursive: true);
    } on FileSystemException catch (e) {
      _log.warning('Couldn’t delete the partial downloads', e);
    }
  }

  // The list.

  static const _keptName = 'feeds.json';

  /// Reading what this device kept, since signing in.
  Future<void> _restoring = Future.value();

  Future<File> _keptFile() async => File('${(await getApplicationSupportDirectory()).path}/$_keptName');

  /// The list this device kept, if it is [user]'s.
  Future<void> _restore(String user) async {
    try {
      final file = await _keptFile();
      if (!await file.exists()) return;
      final kept = jsonDecode(await file.readAsString());
      if (kept case {'user': final String whose, 'feeds': final List<Object?> list} when whose == user && _account.user?.id == user && !loaded) {
        feeds = [for (final f in list) Feed.fromJson(f)];
        _restored = true;
        // The window's sync is on its way with the list as it is now, and
        // YouTube is asked about that, or about this one when it fails. A job
        // with no window asks by itself ([sync]).
        _failedAlready = feedsError != null;
        feedsError = null;
        _sync?.updateFeeds(cloud, sync: _failedAlready);
        notifyListeners();
      }
    } catch (e) {
      _log.info('Couldn’t read the feeds kept here', e);
    }
  }

  Future<void> _keeping = Future.value();
  var _keepSeq = 0;

  /// Keeps the list on this device, or forgets it once signed out.
  Future<void> _keep() => _keeping = _keeping.then((_) async {
    try {
      final file = await _keptFile();
      final user = _account.user?.id;
      if (user == null || _sync == null) {
        if (await file.exists()) await file.delete();
        return;
      }
      if (!known) return;
      await file.parent.create(recursive: true);
      final fresh = File('${file.path}.${DateTime.now().microsecondsSinceEpoch}.${identityHashCode(this)}.${_keepSeq++}.new');
      var renamed = false;
      try {
        await fresh.writeAsString(jsonEncode({'user': user, 'feeds': [for (final f in feeds) f.toJson()]}), flush: true);
        await fresh.rename(file.path);
        renamed = true;
      } finally {
        if (!renamed && await fresh.exists()) await fresh.delete();
      }
    } catch (e) {
      _log.warning('Couldn’t keep the feeds here', e);
    }
  });

  /// The listener's feeds, as the backend answered [fresh], asked when there
  /// had been [edits] here: hands them to the sync, which takes any new one.
  /// Out of date by now, they are asked for again.
  void take(List<Feed> fresh, {required int edits}) {
    final sync = _sync;
    if (sync == null) return;
    if (edits != this.edits) {
      askSoon?.call();
      return;
    }
    final before = {for (final f in feeds) f.id: f};
    final now = [
      for (final f in fresh)
        switch (before[f.id]) {
          final was? when jsonEncode(was) == jsonEncode(f) => was,
          _ => f,
        },
    ];
    feedsError = null;
    _tookAt = DateTime.now();
    if (loaded && listEquals(now, feeds)) return;
    // The first one: all of them, once. iOS waking the app may have begun
    // already, with the list this device kept ([catchUp]), or have some go
    // first, and then the rest ([_firstSome]).
    final all = !loaded && !sync.caughtUp && _firsts == 0;
    final waits = !loaded && _firsts > 0;
    loaded = true;
    feeds = now;
    sync.updateFeeds(cloud, sync: !all && !waits);
    if (all && cloud.isNotEmpty) sync.syncNow();
    unawaited(_keep());
    notifyListeners();
  }

  /// When the backend last answered the list.
  DateTime? _tookAt;

  /// The backend couldn't be asked: the list is what this device kept, if it
  /// kept one.
  void failed(Object error) {
    final sync = _sync;
    if (sync == null || loaded) return;
    if (_restored) {
      if (_failedAlready) return;
      _failedAlready = true;
      if (!sync.caughtUp && _firsts == 0) sync.syncNow();
      return;
    }
    feedsError = error;
    notifyListeners();
  }

  /// Since signing in, with the list this device kept.
  bool _failedAlready = false;

  /// Takes the one feed [feed], changed here.
  void _changed(Feed feed) {
    feeds = [for (final f in feeds) f.id == feed.id ? feed : f];
    unawaited(_keep());
    notifyListeners();
  }

  /// Has the list by the time it completes, if the backend answers.
  Future<void> load() async {
    await _restoring;
    if (!known) await ask?.call();
  }

  /// Says when YouTube answered for the feeds of a round of the sync, by id,
  /// whether or not anything changed, and takes the feeds as they are now.
  Future<void> _report(Map<String, DateTime> checked) async {
    // Only the Cloud's are checked: without it there are none to report.
    if (_account.user?.storageLimitBytes == null && cloud.isEmpty) return;
    final at = edits;
    try {
      final list = await _account.api
        .reportChecked(body: CheckedFeeds(feeds: [
          for (final MapEntry(key: id, value: time) in checked.entries)
            CheckedFeed(feedId: id, checkedAt: time.millisecondsSinceEpoch),
        ], shared: true))
        .asCancellable(_timeout());
      take(list, edits: at);
    } on CancelledException {
      // Signed out, or too slow: the next round says.
    } catch (e) {
      _log.info('Couldn’t say when the feeds were checked', e);
      if (e case ApiStatusException(statusCode: 401)) await _account.refresh(force: true);
    }
  }

  /// Syncs the feeds with YouTube now, completing when that round is done:
  /// what the schedule runs.
  Future<void> sync() => _syncBy((sync) => sync.syncAndWait());

  /// Syncs the feeds unless they were lately, completing when nothing syncs
  /// any more: the app came to the front, or iOS woke it, maybe starting it.
  Future<void> catchUp() async {
    // Away for so long, it may have slept.
    if (!(_sync?.caughtUp ?? false)) _youtube.wake();
    await _account.restored();
    await _syncBy((sync) => sync.catchUp());
  }

  /// Syncs the feeds [ids] first, however lately they were, and the rest if
  /// that's due, completing when nothing syncs any more: our server saw
  /// something new there (pushes.dart).
  Future<void> bring(List<String> ids) => _firstSome(() async {
    // Put in the Cloud on another device since this one last asked.
    final known = {for (final f in cloud) f.id};
    if (_sync != null && !ids.every(known.contains)) await _report(const {});
    await _syncBy((sync) => sync.bring(ids));
  });

  /// iOS woke the app, maybe starting it, for some of the feeds: [sync] has them
  /// go first, and then the rest. Half a minute goes to all of them otherwise, as
  /// the backend answers the list meanwhile ([take]).
  Future<void> _firstSome(Future<void> Function() sync) async {
    _firsts++;
    try {
      if (!(_sync?.caughtUp ?? false)) _youtube.wake();
      await _account.restored();
      await _restoring;
      await sync();
    } finally {
      _firsts--;
    }
  }

  var _firsts = 0;

  /// Has the server wake [device] for what's new in the Cloud.
  Future<void> wakeHere(PushDevice device) => _account.api.setPushDevice(body: device).asCancellable(_timeout());

  /// Goes on with what iOS transferred while the app was suspended or wasn't
  /// running ([SyncEngine.carryOn]): iOS woke it for that, maybe starting it.
  Future<void> carryOn() => _firstSome(() => _syncBy((sync) => sync.carryOn()));

  /// Lets go of what syncs, as iOS is about to suspend the app: the next sync
  /// goes on from there ([SyncEngine.stop]). Whether anything did.
  bool stop() => _sync?.stop() ?? false;

  /// Whether anything syncs now, and once nothing does.
  bool get syncing => _sync?.syncing ?? false;
  Future<void> settled() async => _sync?.settled();

  Future<void> _syncBy(Future<void> Function(SyncEngine) run) async {
    final sync = _sync;
    if (sync == null) return;
    await _restoring;
    // A feed that had no RSS a while ago may have one now, uploaded from
    // another device: without it, each of its videos would be looked up.
    final stale = switch (_tookAt) {
      final at? => DateTime.now().difference(at) > _listFresh,
      null => true,
    };
    if (stale && cloud.any((f) => f.source != null && f.rssUrl == null)) await _report(const {});
    await run(sync);
  }

  /// Syncs now, from the window or the tray.
  void syncNow() {
    unawaited(ask?.call());
    unawaited(sync());
  }

  /// The app came to the front: the feeds sync, if that's due. At launch, the
  /// list as the backend answers it has them sync ([take], [failed]).
  void cameToFront() {
    if (loaded || _failedAlready) unawaited(catchUp());
  }

  /// The whole sync in a few words: the tray's first line.
  String get summary {
    final cloud = this.cloud;
    final phases = [for (final f in cloud) statusOf(f)?.phase ?? FeedPhase.waiting];
    final busy = phases.where((p) => p == FeedPhase.scanning || p == FeedPhase.syncing).length;
    final failed = phases.where((p) => p == FeedPhase.failed).length;
    final offline = cloud.where((f) => switch (statusOf(f)) { FeedSync(phase: FeedPhase.failed, :final error) => unreachable(error), _ => false }).length;
    return switch ((_account, this)) {
      (Account(user: null, restoring: true), _) => 'Starting…',
      (Account(user: null), _) => 'Sign in to sync',
      (_, Feeds(loading: true, feeds: [])) => 'Loading your podcasts…',
      _ when cloud.isEmpty => 'No RSS feeds yet',
      _ when busy > 0 => cloud.length == 1 ? 'Syncing…' : 'Syncing $busy of ${cloud.length} shows…',
      _ when offline > 0 && offline == failed => 'Offline · syncs when you’re back online',
      _ when failed > 0 => failed == 1 ? '1 show couldn’t sync' : '$failed shows couldn’t sync',
      _ when phases.every((p) => p == FeedPhase.upToDate) => 'Up to date',
      _ => 'Waiting to sync',
    };
  }

  /// Looks the YouTube playlist or channel [link], or one video, up on
  /// YouTube and puts it in the listener's Cloud; the sync takes it from
  /// there.
  Future<Feed> add(String link, CancellationToken token) async {
    final sync = _sync;
    if (sync == null) throw StateError('Sign in to add podcasts');
    final feed = await sync.add(link, _life.merge(token).merge(TimeoutCancellationToken(_addTimeout)));
    _added(feed);
    return feed;
  }

  void _added(Feed feed) {
    edits++;
    feeds = [feed, ...feeds.where((f) => f.id != feed.id)];
    _sync?.updateFeeds(cloud);
    unawaited(_keep());
    notifyListeners();
  }

  /// Podcasts of the listener's own: no source, they fill them.
  List<Feed> get own => [for (final f in feeds) if (f.source == null) f];

  /// The plan's storage is full: episodes in the Cloud wait for room, or
  /// some feed stopped on it (507).
  bool get storageFull => waitingForRoom > 0 || cloud.any((f) => switch (statusOf(f)?.error) {
    PlanLimit(storageFull: true) => true,
    _ => false,
  });

  /// Episodes in the Cloud waiting for room in the plan's storage: what the
  /// backend says, or more where this device's sync found more.
  int get waitingForRoom => cloud.fold(0, (n, f) {
    final found = switch (statusOf(f)) {
      FeedSync(error: PlanLimit(storageFull: true), :final waiting) => waiting,
      _ => 0,
    };
    final said = f.waitingCount ?? 0;
    return n + (found > said ? found : said);
  });

  /// Makes a podcast of the listener's own, empty until they add videos, in
  /// their Cloud at once when [inCloud].
  Future<Feed> create(String title, {bool inCloud = false}) async {
    final Feed feed;
    try {
      feed = await _account.api.addFeed(body: NewFeed(title: title, inCloud: inCloud)).asCancellable(_timeout());
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    _added(feed);
    return feed;
  }

  /// Puts [feed], a podcast of the listener's own, in their Cloud: the sync
  /// uploads its videos from the devices that have them.
  Future<Feed> putInCloud(Feed feed) async {
    final Feed updated;
    try {
      updated = await _account.api.putInCloud(feedId: feed.id).asCancellable(_timeout());
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    _added(updated);
    return updated;
  }

  /// The listener's Cloud takes all of [feed], which started at its latest
  /// episodes: the sync brings up the older ones from here on.
  Future<Feed> takeWhole(Feed feed) async {
    final Feed updated;
    try {
      updated = await _account.api.putInCloud(feedId: feed.id, body: const CloudChange(whole: true)).asCancellable(_timeout());
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    _added(updated);
    syncNow();
    return updated;
  }

  /// [feed], a YouTube playlist or channel, keeps only its [latest] episodes
  /// from now on, or all the storage has room for: the older ones leave it at
  /// once, and the sync brings up the ones it lacks.
  Future<Feed> keepLatest(Feed feed, int? latest) async {
    final Feed updated;
    try {
      updated = await _account.api.putInCloud(feedId: feed.id, body: CloudChange(keep: latest ?? 0)).asCancellable(_timeout());
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    edits++;
    _changed(updated);
    _sync?.updateFeeds(cloud);
    _sync?.syncOver(feed.id);
    _madeRoom();
    return updated;
  }

  /// Takes [feed] out of the listener's Cloud, still followed: its audio
  /// stops counting, and is deleted when nobody else holds it. A podcast of
  /// their own stays theirs; a YouTube feed leaves the list.
  Future<void> takeOut(Feed feed) async {
    await _account.api.takeOutOfCloud(feedId: feed.id).asCancellable(_timeout());
    edits++;
    feeds = [
      for (final f in feeds)
        if (f.id != feed.id)
          f
        else if (f.source == null)
          Feed.fromJson({...f.toJson(), 'inCloud': false}..removeWhere((k, _) => const {'rssUrl', 'episodeCount', 'waitingCount', 'heldBytes'}.contains(k))),
    ];
    _sync?.updateFeeds(cloud);
    unawaited(_keep());
    _madeRoom();
    notifyListeners();
  }

  /// Adds the video at [link] to [feed], a podcast of the listener's own;
  /// in the Cloud, this device's sync uploads its audio.
  Future<void> addVideo(Feed feed, String link, CancellationToken token) async {
    final sync = _sync;
    if (sync == null) throw StateError('Sign in to add podcasts');
    await sync.addVideo(feed, link, _life.merge(token).merge(TimeoutCancellationToken(_addTimeout)));
  }

  /// Has this device upload [episode] of [feed], a podcast of the listener's
  /// own, which was added here and never got its audio.
  Future<void> upload(Feed feed, Episode episode) async => _sync?.upload(feed, episode);

  /// Every episode of [feed], those still without audio among them.
  Future<List<Episode>> episodes(Feed feed) => _account.api.listEpisodes(feedId: feed.id).asCancellable(_timeout());

  /// Removes the episode [episodeId] of [feed], a podcast of the
  /// listener's own, and its audio when nobody else holds the video.
  Future<void> removeVideo(Feed feed, String episodeId) async {
    try {
      await _account.api.deleteEpisode(feedId: feed.id, episodeId: episodeId).asCancellable(_timeout());
    } on ApiStatusException catch (e) {
      // Gone already.
      if (e.statusCode != 404) rethrow;
    }
    await _sync?.forget(feed, episodeId);
    _madeRoom();
  }

  /// Storage went down: show it, and retry what was waiting for room.
  void _madeRoom() {
    final waited = storageFull;
    unawaited(ask?.call());
    if (waited) _sync?.syncNow();
  }

  /// Makes [picture] the artwork of [feed], a podcast of the listener's
  /// own: squared and sized for podcast apps, uploaded, and in its RSS.
  /// [progress] counts the upload's bytes.
  Future<Feed> setArtwork(Feed feed, Uint8List picture, {void Function(double)? progress}) async {
    final artwork = await podcastArtwork(picture);
    final Feed updated;
    try {
      updated = (await uploadThrough(
        _http,
        UploadFile.image(artwork, 'image/jpeg'),
        presign: (request) => _account.api.createImageUpload(feedId: feed.id, body: request),
        complete: () => _account.api.completeImage(feedId: feed.id),
        progress: (done, total) => progress?.call(done / total),
        token: _life.merge(TimeoutCancellationToken(_addTimeout)),
      ))!;
    } on ApiStatusException catch (e) {
      throw PlanLimit.of(e) ?? e;
    }
    edits++;
    _changed(updated);
    return updated;
  }

  /// Makes [feed], a podcast of the listener's own, public (a page on
  /// listenjar.com, at its `pageUrl`) or private again; throws when it
  /// couldn't, and it stays as it was.
  Future<Feed> setVisibility(Feed feed, FeedVisibility visibility) async {
    final updated = await _account.api
      .setFeedVisibility(feedId: feed.id, body: VisibilityChange(visibility: visibility))
      .asCancellable(_timeout());
    edits++;
    _changed(updated);
    return updated;
  }

  /// Deletes [feed], a podcast of the listener's own, with everything
  /// uploaded to it; throws when it couldn't, and the feed stays.
  Future<void> remove(Feed feed) async {
    await _account.api.deleteFeed(feedId: feed.id).asCancellable(_timeout());
    edits++;
    feeds = feeds.where((f) => f.id != feed.id).toList();
    _sync?.updateFeeds(cloud);
    unawaited(_keep());
    _madeRoom();
    notifyListeners();
  }

  /// Quiet once disposed: calls in flight then finish into nothing.
  @override
  void notifyListeners() {
    if (!_life.isCancelled) super.notifyListeners();
  }

  @override
  void dispose() {
    _life.cancel();
    _http.close(force: true);
    _account.removeListener(_follow);
    unawaited(_sync?.close());
    super.dispose();
  }
}
