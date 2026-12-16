// This device and the listener's Listenjar account, in step, in one call
// (sync, public.yaml). It answers the account, its plan and storage
// (account.dart), and its feeds (feeds.dart); and on every paid plan (Local
// YouTube, RSS 10 GB, RSS 100 GB) it keeps the library the same on each
// of the listener's devices: the RSS shows they follow, by feed URL, and the
// YouTube playlists and channels, by their canonical URL; and where they are
// in each of their episodes, an RSS episode by its guid and a YouTube video
// by its id (sync.dart's episodeIdOf), which any device works out from the
// video alone. On a plan with the Cloud, podcasts of the listener's own come
// to every device as their feeds (cloud_shows.dart), and where they are in
// them goes under each one's `Feed.libraryUrl`; on Local YouTube they stay
// on the device they were made on. A single video, and a show they only
// looked at, isn't in it, and nothing of one is sent. What plays and Up Next
// are each device's own, and so are downloads and settings. None of it counts
// against the plan's storage, which is uploaded audio only.
//
// Nothing is pushed here: the app asks when it has reason to. On signing in
// and at launch; on coming to the front, and going away from it with changes
// to send; back online; shortly after the listener changes what they follow
// or marks episodes; on pause; on "Sync now"; every hour in front; and every
// few minutes of playback, shown or not. A window in the tray that plays
// nothing asks nothing: the hourly YouTube sync (feeds.dart) is all it does.
//
// What changed here since the Cloud last had it is sent: an episode whose
// played_at isn't its cloud_played_at, a show that differs from its
// cloud_follows (library.dart). The server keeps places only in shows it
// knows as followed or hosts itself: follows go first, and a place goes under
// the URL the Cloud has for its show. The server keeps the newest of each and
// answers what others changed and what lost, so a device takes everything
// answered, but for what the listener changed meanwhile, which goes next.
// Never the place in the episode loaded in the player: that waits until
// another is.
import 'dart:async';
import 'dart:convert';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:logging/logging.dart';
import 'db.dart';

import 'account.dart';
import 'backend/api.dart';
import 'feeds.dart';
import 'library.dart';
import 'links.dart' show canonicalSourceUrl, parseYouTubeLink;
import 'player.dart';
import 'podcasts.dart';
import 'sync.dart' show episodeIdOf;

final _log = Logger('backend sync');

/// After the library changes, so a burst makes one call.
const _settle = Duration(seconds: 5);

/// While playing, for where the listener is.
const _whilePlaying = Duration(minutes: 5);

const _whileInFront = Duration(hours: 1);

/// Coming to the front this soon after the last call, with nothing to send,
/// asks nothing.
const _fresh = Duration(seconds: 15);

/// After a call that failed, doubling from the first to the second.
const _retries = (Duration(minutes: 1), Duration(hours: 1));

/// A show that couldn't be followed is tried again after this.
const _retryFollow = Duration(hours: 1);

/// Records of a kind a call sends: fewer than the API takes, so a call of the
/// longest is well under its size.
const _most = 200;

/// The plan a checkout opened this recently may still be on its way: it's
/// asked about on coming back from it, and again after each of these.
const _checkout = Duration(hours: 1);
const _planChecks = [Duration(seconds: 2), Duration(seconds: 5), Duration(seconds: 15), Duration(seconds: 45)];

/// What changed here and is in a call, or [all] there is of it.
typedef _Changes = ({List<Follow> follows, List<({int id, EpisodeState state})> episodes, Set<String> unsent, bool all});

const _Changes _none = (follows: [], episodes: [], unsent: {}, all: true);

/// The shows followed here that the library has, by [_key]: an RSS show by
/// its feed, a YouTube playlist or channel by its source, and on a plan with
/// the Cloud a podcast of the listener's own by its `Feed.libraryUrl`, which
/// comes and goes with its feed instead of as a follow.
typedef _Shows = Map<String, ({int id, String url, int followedAt, PodcastKind kind})>;

/// A show's URL as the library keys it: one of the listener's own podcasts'
/// as it is, any other canonical.
String _key(String url) => url.startsWith(_ownPrefix) ? url : canonicalSourceUrl(url);

const _ownPrefix = 'listenjar:podcasts/';

final class BackendSync {
  BackendSync(this._account, this._feeds, this._podcasts, this._player) {
    _feeds
      ..ask = sync
      ..askSoon = (() {
        if (_front) _syncSoon();
      });
    _account.addListener(_accountChanged);
    _library.addListener(_libraryChanged);
    _player.addListener(_playerChanged);
    _hourly = Timer.periodic(_whileInFront, (_) {
      if (_front) unawaited(sync());
    });
    _accountChanged();
  }

  final Account _account;
  final Feeds _feeds;
  final Podcasts _podcasts;
  final Player _player;

  /// Called once when returning from Stripe Checkout updates the account to a paid plan.
  void Function(User user)? onCheckoutPlan;
  Library get _library => _podcasts.library;
  Database get _db => _library.database;
  final _life = CancellationToken();

  late final Timer _hourly;

  /// Whether the window is there to see.
  bool _front = false;

  /// When the last call was made, and when one was answered.
  DateTime? _asked;
  DateTime? syncedAt;
  Object? error;

  /// Whether the library syncs between the listener's devices: signed in, on
  /// a paid plan.
  bool get library => _account.user?.plan == Plan.paid;

  /// Whether podcasts of the listener's own are in it: on a plan with the
  /// Cloud, where they are feeds.
  bool get _own => library && _account.user?.storageLimitBytes != null;

  // When.

  /// Who is signed in, and what they have, as last seen.
  (String, Plan, int?)? _as;

  /// Cancelled once whoever was signed in isn't: the shows their sync was
  /// following here stop coming.
  var _signedIn = CancellationToken();

  void _accountChanged() {
    final now = switch (_account.user) {
      final user? => (user.id, user.plan, user.storageLimitBytes),
      null => null,
    };
    if (now == _as) return;
    final signedIn = _as == null;
    if (now?.$1 != _as?.$1) {
      _signedIn.cancel();
      _signedIn = CancellationToken();
      _unfollowable.clear();
    }
    _as = now;
    _soon?.cancel();
    _retry?.cancel();
    if (now == null) return;
    // A page back from Stripe (stripe_page_web.dart) knows who is signed in
    // only now: the plan may still be on its way.
    if (signedIn && _front && _stripeOpened) {
      unawaited(_awaitPlan());
    } else {
      unawaited(sync());
    }
  }

  /// Whether Stripe was opened lately enough that the plan may yet change.
  bool get _stripeOpened => switch (_account.stripeOpenedAt) {
    final at? => DateTime.now().difference(at) < _checkout,
    null => false,
  };

  /// The window came to the front, or is back from a browser, where they may
  /// have paid.
  void cameToFront() {
    _front = true;
    if (_stripeOpened) {
      unawaited(_awaitPlan());
      return;
    }
    final asked = _asked;
    if (asked == null || DateTime.now().difference(asked) > _fresh || _changed()) unawaited(sync());
  }

  /// The window went away: what changed goes before the system stops the app.
  void leftFront() {
    _front = false;
    if (_changed()) unawaited(sync());
  }

  bool _awaiting = false;

  Future<void> _awaitPlan() async {
    // Nobody yet: who is signed in is still being read, and asks then.
    if (_awaiting || _account.user == null) return;
    _awaiting = true;
    final before = _as;
    try {
      await sync();
      for (final wait in _planChecks) {
        if (_as != before || !_front || _life.isCancelled) break;
        await Future<void>.delayed(wait).asCancellable(_life);
        await sync();
      }
      if (_as != before) {
        _account.stripeOpenedAt = null;
        if (_account.user case final user? when user.plan == Plan.paid) {
          onCheckoutPlan?.call(user);
        }
      }
    } on CancelledException {
      // Closed.
    } finally {
      _awaiting = false;
    }
  }

  Timer? _soon;

  void _syncSoon() {
    if (_soon?.isActive ?? false) return;
    _soon = Timer(_settle, () => unawaited(sync()));
  }

  void _libraryChanged() {
    if (!library) return;
    _applyEpisodes();
    // The episode playing moves on by itself: it has its own clock.
    if (_retry?.isActive ?? false) return;
    if (_changed(but: _player.playing ? _library.nowPlaying : null)) _syncSoon();
  }

  bool _playing = false;
  Timer? _played;

  void _playerChanged() {
    final playing = _player.playing;
    if (playing == _playing) return;
    _playing = playing;
    _played?.cancel();
    if (playing) {
      _played = Timer.periodic(_whilePlaying, (_) {
        if (_changed()) unawaited(sync());
      });
    } else if (_changed()) {
      unawaited(sync());
    }
  }

  /// After a call that failed, the changes of this device wait for this.
  Timer? _retry;
  var _retryIn = _retries.$1;

  void _retryLater() {
    _retry?.cancel();
    _retry = Timer(_retryIn, () {
      if (_front || _playing) unawaited(sync());
    });
    final next = _retryIn * 2;
    _retryIn = next > _retries.$2 ? _retries.$2 : next;
  }

  // The calls.

  Future<void>? _pass;
  bool _again = false;

  /// Syncs now, or again right after the sync running, which may have missed
  /// why.
  Future<void> sync() {
    if (_account.user == null || _life.isCancelled) return Future.value();
    _soon?.cancel();
    if (_pass case final running?) {
      _again = true;
      return running;
    }
    return _pass = () async {
      try {
        do {
          _again = false;
          await _run();
        } while (_again && _account.user != null && !_life.isCancelled);
      } finally {
        _pass = null;
      }
    }();
  }

  Future<void> _run() async {
    final user = _account.user!;
    _asked = DateTime.now();
    try {
      var cloud = library;
      while (true) {
        if (cloud) _startFor(user.id);
        final shows = _shows();
        final mine = cloud ? _changes(shows) : _none;
        final edits = _feeds.edits;
        final answer = await _account.api
          .sync(body: SyncRequest(
            since: cloud ? _version : 0,
            follows: mine.follows,
            episodes: [for (final e in mine.episodes) e.state],
            shared: true,
          ))
          .asCancellable(_life.merge(_account.timeout()));
        if (_account.user?.id != user.id) return;
        _account.take(answer.user);
        _feeds.take(answer.feeds, edits: edits);
        // Without a plan nothing sent was kept, and nothing is answered.
        cloud = answer.user.plan == Plan.paid;
        if (!cloud) break;
        _startFor(user.id);
        _agree(mine, answer, shows);
        _applyEpisodes();
        if (answer.more || !mine.all) continue;
        _forgetGone(answer.feeds);
        break;
      }
      syncedAt = DateTime.now();
      error = null;
      _retry?.cancel();
      _retryIn = _retries.$1;
      if (cloud) unawaited(_applyFollows());
    } on CancelledException catch (e) {
      if (_life.isCancelled) return;
      _failed(e);
    } catch (e, stack) {
      _failed(e, stack);
    }
  }

  void _failed(Object e, [StackTrace? stack]) {
    error = e;
    _log.warning('Sync failed', e, stack);
    _feeds.failed(e);
    // Signed out elsewhere, maybe: the account finds out.
    if (e case ApiStatusException(statusCode: 401)) {
      unawaited(_account.refresh(force: true));
    } else {
      _retryLater();
    }
  }

  // What changed here.

  bool _changed({int? but}) => library && (_changes(_shows(), most: 1, but: but) != _none);

  /// A listener new to this device: their library and this device's own are
  /// merged, the newer change of each. Another account's was emptied as they
  /// signed in (main.dart).
  void _startFor(String user) {
    if (_setting('sync_user') == user) return;
    _transaction(() {
      _db
        ..execute('delete from cloud_follows')
        ..execute('delete from cloud_episodes')
        ..execute('update episodes set cloud_played_at = null where cloud_played_at is not null');
      _set('sync_user', user);
      _set('sync_version', '0');
    });
  }

  int get _version => int.tryParse(_setting('sync_version') ?? '') ?? 0;

  /// The shows followed here that the library has.
  _Shows _shows() {
    final own = _own;
    return {
      for (final p in _library.podcasts)
        if (p.kind == PodcastKind.rss || p.kind == PodcastKind.youtubeFeed)
          canonicalSourceUrl(p.feedUrl): (
            id: p.id,
            url: p.kind == PodcastKind.rss ? p.feedUrl : canonicalSourceUrl(p.feedUrl),
            followedAt: p.subscribedAt.millisecondsSinceEpoch,
            kind: p.kind,
          )
        else if (p.isOwn && own && p.cloudFeedId != null)
          '$_ownPrefix${p.cloudFeedId}': (
            id: p.id,
            url: '$_ownPrefix${p.cloudFeedId}',
            followedAt: p.subscribedAt.millisecondsSinceEpoch,
            kind: p.kind,
          ),
    };
  }

  /// What changed here since the Cloud had it, [most] of each kind, leaving
  /// the episode [but] be.
  _Changes _changes(_Shows shows, {int most = _most, int? but}) {
    final follows = _changedFollows(shows);
    // Episodes of followed RSS shows by the guid their feed gives them, and
    // YouTube videos by their id, of the show they were played in. The
    // lengths are what the API takes of a key. While follows are left for
    // another call, they wait for that one.
    final rows = follows.length > most ? const <Row>[] : _db.select('''
      select e.id, p.kind, p.feed_url, p.cloud_feed_id, e.guid, e.source_url, e.position_ms, e.played, e.played_at
      from episodes e join podcasts p on p.id is e.podcast_id
      where e.played_at is not null and e.cloud_played_at is not e.played_at
        and p.followed is 1 and e.id is not ? and length(p.feed_url) <= 1000
        and (
          (p.kind is 'rss' and e.audio_url is not null and length(e.guid) between 1 and 1000)
          or (p.kind is 'youtubeFeed' and e.source_url is not null)
          or (p.kind is 'own' and ? and p.cloud_feed_id is not null and e.source_url is not null)
        )
      order by e.played_at desc limit ?
    ''', [but, _own ? 1 : 0, most + 1]);
    if (follows.isEmpty && rows.isEmpty) return _none;
    final known = _cloudUrls();
    String showOf(Row r) => switch (r['kind']) {
      'own' => '$_ownPrefix${r['cloud_feed_id']}',
      'youtubeFeed' => canonicalSourceUrl(r['feed_url'] as String),
      _ => known[canonicalSourceUrl(r['feed_url'] as String)] ?? r['feed_url'] as String,
    };
    return (
      follows: follows.take(most).toList(),
      episodes: [
        for (final r in rows.take(most))
          (
            id: r['id'] as int,
            state: EpisodeState(
              show: showOf(r),
              guid: r['kind'] == 'rss' ? r['guid'] as String : episodeIdOf(canonicalSourceUrl(r['source_url'] as String)),
              positionMs: r['position_ms'] as int,
              played: r['played'] == 1,
              playedAt: r['played_at'] as int,
            ),
          ),
      ],
      unsent: {for (final f in follows.skip(most)) f.url},
      all: follows.length <= most && rows.length <= most,
    );
  }

  /// The URL the Cloud has for each show it knows, by its canonical one: the
  /// feed here may be spelled otherwise, or have moved to `https`.
  Map<String, String> _cloudUrls() => {
    for (final r in _db.select('select url from cloud_follows order by removed desc'))
      canonicalSourceUrl(r['url'] as String): r['url'] as String,
  };

  List<Follow> _changedFollows(_Shows shows) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final known = <String>{};
    final changed = <Follow>[];
    for (final r in _db.select('select url, changed_at, removed, waiting from cloud_follows')) {
      final url = r['url'] as String;
      final show = shows[_key(url)];
      final removed = r['removed'] == 1;
      known.add(_key(url));
      if (r['waiting'] == 1 || removed == (show == null)) continue;
      final after = (r['changed_at'] as int) + 1;
      if (show == null) {
        changed.add(Follow(url: url, changedAt: now > after ? now : after, removed: true));
      } else if (show.kind != PodcastKind.own) {
        changed.add(Follow(url: url, changedAt: show.followedAt > after ? show.followedAt : after));
      }
    }
    for (final MapEntry(key: url, value: show) in shows.entries) {
      // A podcast of the listener's own comes and goes with its feed.
      if (show.kind == PodcastKind.own || known.contains(url) || show.url.length > 1000) continue;
      changed.add(Follow(url: show.url, changedAt: show.followedAt));
    }
    return changed;
  }

  // What the Cloud answered.

  /// Notes what the Cloud has now: what it took of [mine], sent when the
  /// shows here were [before], and what it [answer]ed.
  void _agree(_Changes mine, SyncResponse answer, _Shows before) => _transaction(() {
    final now = _shows();
    final lost = {for (final f in answer.follows) f.url};
    void follow(Follow f, {required bool waiting}) => _db.execute(
      '''
        insert into cloud_follows (url, changed_at, removed, waiting) values (?, ?, ?, ?)
        on conflict (url) do update set
          changed_at = excluded.changed_at, removed = excluded.removed, waiting = excluded.waiting
      ''',
      [f.url, f.changedAt, f.removed == true ? 1 : 0, waiting ? 1 : 0],
    );
    for (final f in mine.follows) {
      if (!lost.contains(f.url)) follow(f, waiting: false);
    }
    for (final f in answer.follows) {
      // Changed here as well, and next to be sent: the Cloud then says.
      if (mine.unsent.contains(f.url)) continue;
      final url = _key(f.url);
      // Nor is it undone here when the listener changed it meanwhile.
      final here = now.containsKey(url);
      follow(f, waiting: here == before.containsKey(url) && here == (f.removed == true));
    }
    for (final e in mine.episodes) {
      _db.execute('update episodes set cloud_played_at = ? where id is ?', [e.state.playedAt, e.id]);
    }
    for (final e in answer.episodes) {
      _db.execute(
        '''
          insert into cloud_episodes (show, guid, position_ms, played, played_at) values (?, ?, ?, ?, ?)
          on conflict (show, guid) do update set
            position_ms = excluded.position_ms, played = excluded.played, played_at = excluded.played_at
        ''',
        [e.show, e.guid, e.positionMs, e.played ? 1 : 0, e.playedAt],
      );
    }
    _set('sync_version', '${answer.version}');
  });

  /// Forgets the places waiting here for shows that left the library, once the
  /// Cloud has said all it has: what is followed, and the listener's own
  /// podcasts among the [feeds].
  void _forgetGone(List<Feed> feeds) => _db.execute(
    '''
      delete from cloud_episodes
      where show not in (select url from cloud_follows where removed is 0) and show not in (select value from json_each(?))
    ''',
    [jsonEncode([for (final f in feeds) if (f.source == null) f.libraryUrl])],
  );

  /// Puts the places the Cloud has on their episodes, once they are here and
  /// not loaded in the player. Played here since, an episode is sent instead.
  void _applyEpisodes() {
    final waiting = _db.select('select distinct show from cloud_episodes');
    if (waiting.isEmpty) return;
    final shows = _shows();
    // The episode loaded in the player, whichever show it was played in.
    const loaded = '''
      (select s.id from now_playing n join episodes o on o.id is n.episode_id
        join episodes s on s.id = o.id or s.source_url = o.source_url where n.id is 1)
    ''';
    const rss = 'w.show is ? and e.podcast_id is ? and e.guid is w.guid and e.audio_url is not null';
    // A video by its id, worked out here from its source.
    const video = 'w.show is ? and w.guid is ? and e.id is ?';
    var moved = 0;
    void apply(String here, List<Object?> args, int show) {
      _db.execute('''
        update episodes as e set
          position_ms = w.position_ms, played = w.played, played_at = w.played_at, cloud_played_at = w.played_at
        from cloud_episodes w
        where $here and e.cloud_played_at is e.played_at and e.id not in $loaded
      ''', args);
      moved += _db.updatedRows;
      if (_db.updatedRows > 0) _library.sharePlaces(show);
      _db.execute('''
        delete from cloud_episodes as w where exists (
          select 1 from episodes e
          where $here and (e.id not in $loaded or e.cloud_played_at is not e.played_at)
        )
      ''', args);
    }
    _transaction(() {
      for (final r in waiting) {
        final url = r['show'] as String;
        final show = shows[_key(url)];
        if (show == null) continue;
        if (show.kind == PodcastKind.rss) {
          apply(rss, [url, show.id], show.id);
          continue;
        }
        final videos = {
          for (final e in _db.select('select id, source_url from episodes where podcast_id is ? and source_url is not null', [show.id]))
            episodeIdOf(canonicalSourceUrl(e['source_url'] as String)): e['id'] as int,
        };
        for (final w in _db.select('select guid from cloud_episodes where show is ?', [url])) {
          final guid = w['guid'] as String;
          if (videos[guid] case final id?) apply(video, [url, guid, id], show.id);
        }
      }
    });
    if (moved > 0) _library.reload();
  }

  bool _following = false;

  /// Shows the Cloud has that couldn't be followed here, and when.
  final _unfollowable = <String, DateTime>{};

  /// Follows and lets go of the shows the Cloud says, whose feeds may take a
  /// while to answer.
  Future<void> _applyFollows() async {
    if (_following) return;
    _following = true;
    final signedIn = _signedIn;
    try {
      while (library && !_life.isCancelled && !signedIn.isCancelled) {
        final next = _db.select('select url, changed_at, removed from cloud_follows where waiting is 1').where((r) {
          final failed = _unfollowable[r['url']];
          return failed == null || DateTime.now().difference(failed) > _retryFollow;
        }).firstOrNull;
        if (next == null) break;
        final url = next['url'] as String;
        try {
          await _applyFollow(url, signedIn, removed: next['removed'] == 1);
          _unfollowable.remove(url);
          _db.execute('update cloud_follows set waiting = 0 where url is ? and changed_at is ?', [url, next['changed_at']]);
        } catch (e) {
          if (_life.isCancelled || signedIn.isCancelled) return;
          _log.warning('Couldn’t ${next['removed'] == 1 ? 'let go of' : 'follow'} $url as on another device', e);
          _unfollowable[url] = DateTime.now();
        }
      }
      _applyEpisodes();
    } finally {
      _following = false;
    }
  }

  /// Follows an RSS show, or a YouTube playlist or channel, as another
  /// device did, or lets go of it, unless [signedIn] is cancelled first. A
  /// single video here is this device's alone.
  Future<void> _applyFollow(String url, CancellationToken signedIn, {required bool removed}) async {
    final youtube = parseYouTubeLink(url);
    if (youtube?.kind == SourceKind.video) return;
    final here = youtube == null ? _library.podcastByUrl(url) : _library.podcastBySource(url);
    if (here != null && here.kind != PodcastKind.rss && here.kind != PodcastKind.youtubeFeed) return;
    final token = _life.merge(signedIn).merge(TimeoutCancellationToken(const Duration(minutes: 2)));
    if (removed) {
      if (here != null && here.followed) await _podcasts.unfollow(here);
    } else if (here == null || !here.followed) {
      await (youtube == null ? _podcasts.follow(Uri.parse(url), token) : _podcasts.followYouTube(youtube, token));
    }
  }

  // The library's database.

  void _transaction(void Function() change) {
    _db.execute('begin');
    try {
      change();
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
  }

  String? _setting(String key) =>
    _db.select('select value from settings where key is ?', [key]).firstOrNull?['value'] as String?;

  void _set(String key, String value) => _db.execute(
    'insert into settings (key, value) values (?, ?) on conflict (key) do update set value = excluded.value',
    [key, value],
  );

  void close() {
    _life.cancel();
    for (final timer in [_hourly, _soon, _played, _retry]) {
      timer?.cancel();
    }
    _account.removeListener(_accountChanged);
    _library.removeListener(_libraryChanged);
    _player.removeListener(_playerChanged);
  }
}
