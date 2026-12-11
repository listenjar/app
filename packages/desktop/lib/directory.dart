// Finding podcasts: Apple's podcast directory, the one AntennaPod and most
// open-source players search by default. Free, keyless and the biggest
// catalogue; the app asks it straight from the device first, so on a working
// connection search terms go to Apple and nowhere else. When Apple's edge
// stalls, drops or blocks the device, requests hedge and fall back through
// Listenjar's API (`/directory/*`), which caches answers briefly and never
// logs search terms. Its charts fill the search page before anyone types. No
// widgets here.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:cancellation_token/cancellation_token.dart';

import 'config.dart';
import 'links.dart' show ApplePodcastsLink, canonicalSourceUrl;
import 'log.dart';
import 'net.dart' as net;
import 'os.dart';
import 'rss.dart' show userAgent;

final _log = Logger('directory');

const _timeout = Duration(seconds: 10);

/// How long to stay on Listenjar's fallback after direct Apple failed or
/// stalled, before probing Apple directly again.
const _directDownFor = Duration(minutes: 5);

/// How long to wait on a direct request before starting Listenjar's fallback
/// in parallel; scales down with [net.silence] in tests.
Duration get _hedge => net.silence < const Duration(seconds: 4) ? net.silence ~/ 2 : const Duration(seconds: 4);

/// How many times the chart's new address is asked: it says nothing for
/// half a minute and then answers 504 one ask in four or more (December
/// 2026, every region), and the next ask mostly answers within 3 s.
const _chartTries = 3;

/// Apple's copy of an episode's artwork, with what tells which episode it
/// is: its guid, else its audio's URL.
typedef AppleEpisodeArt = ({String? guid, String? audioUrl, String artworkUrl});

/// A show the directory knows.
final class DirectoryPodcast {
  const DirectoryPodcast({
    required this.title,
    required this.author,
    required this.feedUrl,
    required this.artworkUrl,
    required this.genre,
    required this.episodeCount,
  });
  final String title;
  final String author;
  final String feedUrl;
  final String? artworkUrl;
  final String? genre;
  final int? episodeCount;
}

/// An episode the directory knows, and the show it's in. Its feed has the
/// episode itself: the one with its guid, else with its audio.
final class DirectoryEpisode {
  const DirectoryEpisode({
    required this.id,
    required this.title,
    required this.show,
    required this.feedUrl,
    required this.guid,
    required this.audioUrl,
    required this.artworkUrl,
    required this.publishedAt,
    required this.duration,
  });

  /// Apple's, its `trackId`.
  final int id;
  final String title;

  /// The show's title.
  final String show;
  final String feedUrl;
  final String? guid;
  final String? audioUrl;
  final String? artworkUrl;
  final DateTime? publishedAt;
  final Duration? duration;
}

final class PodcastDirectory {
  PodcastDirectory({Uri? fallback}) : _fallback = fallback ?? currentConfig().api;

  final Uri _fallback;
  final _http = HttpClient()
    ..connectionTimeout = _timeout
    ..userAgent = userAgent;

  /// When direct requests to `itunes.apple.com` should be tried again, after a
  /// failure or stall sent the app through Listenjar's fallback.
  DateTime? _directDownUntil;

  /// The storefront the charts and search answer for: the device's region.
  String get _country {
    final locale = Platform.localeName; // en_US, en-GB, de_DE.UTF-8
    final match = RegExp(r'[_-]([A-Za-z]{2})\b').firstMatch(locale);
    return (match?.group(1) ?? 'us').toLowerCase();
  }

  List<DirectoryPodcast>? _charts;

  /// The app woke or moved networks: drop idle sockets and try Apple directly
  /// again.
  void wake() {
    net.closeIdle(_http);
    _directDownUntil = null;
  }

  /// Shows whose names or makers match [query].
  Future<List<DirectoryPodcast>> search(String query, CancellationToken token) async {
    final json = await _searchRaw(term: query, entity: 'podcast', limit: 40, country: _country, token: token, what: 'search shows');
    return _results(json);
  }

  /// Episodes whose names, notes or shows match [query].
  Future<List<DirectoryEpisode>> searchEpisodes(String query, CancellationToken token) async {
    final json = await _searchRaw(term: query, entity: 'podcastEpisode', limit: 40, country: _country, token: token, what: 'search episodes');
    return [
      for (final r in (json['results'] as List?) ?? const [])
        if (r case {'trackId': final int id, 'feedUrl': final String feed, 'trackName': final String title} when feed.isNotEmpty)
          DirectoryEpisode(
            id: id,
            title: title,
            show: r['collectionName'] as String? ?? '',
            feedUrl: feed,
            guid: r['episodeGuid'] as String?,
            audioUrl: r['episodeUrl'] as String?,
            artworkUrl: r['artworkUrl600'] as String? ?? r['artworkUrl160'] as String?,
            publishedAt: DateTime.tryParse(r['releaseDate'] as String? ?? ''),
            duration: switch (r['trackTimeMillis']) {
              final int ms when ms > 0 => Duration(milliseconds: ms),
              _ => null,
            },
          ),
    ];
  }

  /// The region's top shows, asked once per launch.
  Future<List<DirectoryPodcast>> charts(CancellationToken token) async {
    if (_charts case final charts?) return charts;
    var onNewChart = false;
    final found = await _ask(
      'charts',
      (t) => _directCharts(t, onNewChart: (asking) => onNewChart = asking),
      (t) async => _results(await _getFallback('/directory/charts', {'country': _country}, t)),
      token,
      // When the old chart on itunes.apple.com answered 200 (empty) and only
      // rss.marketingtools.apple.com stalled or failed, itunes.apple.com is still up.
      markDirectDown: () => !onNewChart,
    );
    return _charts = found;
  }

  Future<List<DirectoryPodcast>> _directCharts(CancellationToken token, {required void Function(bool) onNewChart}) async {
    final ids = await _chart(token, onNewChart: onNewChart);
    onNewChart(false);
    if (ids.isEmpty) return const [];
    final found = _results(await _getDirect(Uri.https('itunes.apple.com', '/lookup', {'id': ids.join(','), 'entity': 'podcast', 'country': _country}), token));
    // Lookup answers in its own order; the chart's is the point.
    final rank = {for (final (i, id) in ids.indexed) id: i};
    found.sort((a, b) => (rank[a._id] ?? 999).compareTo(rank[b._id] ?? 999));
    return found;
  }

  /// Apple's ids of the region's top shows, best first. Apple keeps the
  /// chart at two addresses, the same 50 shows in the same order: the old
  /// one, on the host search asks, answers within half a second; the new
  /// one often goes silent ([_chartTries]), so it's asked only when the old
  /// one fails.
  Future<List<String>> _chart(CancellationToken token, {required void Function(bool) onNewChart}) async {
    var oldAnswered = false;
    try {
      final json = await _getDirect(Uri.https('itunes.apple.com', '/$_country/rss/toppodcasts/limit=50/json'), token);
      oldAnswered = true;
      final entries = switch ((json['feed'] as Map?)?['entry']) {
        final List all => all,
        final Map one => [one], // a chart of one is the entry itself
        _ => const [],
      };
      final ids = [
        for (final e in entries)
          if (e case {'id': {'attributes': {'im:id': final String id}}}) id,
      ];
      if (ids.isNotEmpty) return ids;
      _log.info('The old chart is empty; asking the new one');
    } on CancelledException {
      rethrow;
    } catch (e) {
      _log.info('The old chart failed; asking the new one', e);
    }
    onNewChart(oldAnswered);
    final url = Uri.parse('https://rss.marketingtools.apple.com/api/v2/$_country/podcasts/top/50/podcasts.json');
    for (var tries = 1; ; tries++) {
      try {
        final json = await _getDirect(url, token);
        return [
          for (final r in ((json['feed'] as Map?)?['results'] as List?) ?? const [])
            if (r case {'id': final String id}) id,
        ];
      } on CancelledException {
        rethrow;
      } catch (e) {
        if (tries == _chartTries || !net.unreachable(e)) rethrow;
      }
    }
  }

  /// The feed behind an Apple Podcasts [link], and the episode's guid in it
  /// when the link names one Apple still lists among the show's latest 200.
  /// Null when Apple shares no feed for the show: one it hosts itself, or
  /// gone from the directory.
  Future<({String feedUrl, String? episodeGuid})?> applePodcast(ApplePodcastsLink link, CancellationToken token) async {
    final query = {
      'id': link.showId,
      if (link.episodeId != null) ...{'entity': 'podcastEpisode', 'limit': '200'},
    };
    final json = await _lookupRaw(query, token, what: 'lookup Apple link');
    final results = (json['results'] as List?)?.cast<Map<String, Object?>>() ?? const [];
    final feed = results.map((r) => r['feedUrl']).whereType<String>().where((f) => f.isNotEmpty).firstOrNull;
    if (feed == null) return null;
    final episode = results.where((r) => '${r['trackId']}' == link.episodeId).firstOrNull;
    return (feedUrl: feed, episodeGuid: episode?['episodeGuid'] as String?);
  }

  /// Apple's id for the show whose feed is at [feedUrl], found by searching
  /// for its [title] in the device's storefront, then the US one. Null when
  /// Apple lists no show at that feed.
  Future<int?> appleId(String title, String feedUrl, CancellationToken token) async {
    final want = canonicalSourceUrl(feedUrl);
    for (final country in {_country, 'us'}) {
      final json = await _searchRaw(term: title, entity: 'podcast', limit: 50, country: country, token: token, what: 'find Apple id');
      for (final r in (json['results'] as List?) ?? const []) {
        if (r case {'feedUrl': final String feed, 'collectionId': final int id} when canonicalSourceUrl(feed) == want) return id;
      }
    }
    return null;
  }

  /// Apple's copies of the artwork of the latest 200 episodes of the show
  /// Apple knows as [appleId]: each episode's own picture where it has one,
  /// else the show's, served from Apple's image servers at 600 px.
  Future<List<AppleEpisodeArt>> episodeArtwork(int appleId, CancellationToken token) async {
    final json = await _lookupRaw(
      {'id': '$appleId', 'entity': 'podcastEpisode', 'limit': '200', 'country': _country},
      token,
      what: 'episode artwork',
    );
    return [
      for (final r in (json['results'] as List?) ?? const [])
        if (r case {'wrapperType': 'podcastEpisode'})
          if (r['artworkUrl600'] ?? r['artworkUrl160'] case final String art when art.isNotEmpty)
            (guid: r['episodeGuid'] as String?, audioUrl: r['episodeUrl'] as String?, artworkUrl: art),
    ];
  }

  Future<Map<String, Object?>> _searchRaw({
    required String term,
    required String entity,
    required int limit,
    required String country,
    required CancellationToken token,
    required String what,
  }) => _ask(
    what,
    (t) => _getDirect(
      Uri.https('itunes.apple.com', '/search', {'media': 'podcast', 'entity': entity, 'limit': '$limit', 'country': country, 'term': term}),
      t,
    ),
    (t) => _getFallback('/directory/search', {'term': term, 'entity': entity, 'limit': '$limit', 'country': country}, t),
    token,
  );

  Future<Map<String, Object?>> _lookupRaw(Map<String, String> query, CancellationToken token, {required String what}) => _ask(
    what,
    (t) => _getDirect(Uri.https('itunes.apple.com', '/lookup', query), t),
    (t) => _getFallback('/directory/lookup', query, t),
    token,
  );

  Future<T> _ask<T>(
    String what,
    Future<T> Function(CancellationToken) direct,
    Future<T> Function(CancellationToken) fallback,
    CancellationToken token, {
    bool Function()? markDirectDown,
  }) => traced(_log, what, () async {
    final downUntil = _directDownUntil;
    if (downUntil != null && DateTime.now().isBefore(downUntil)) {
      try {
        return await fallback(token);
      } on CancelledException {
        rethrow;
      } catch (e) {
        _directDownUntil = null;
        _log.info('$what: fallback failed; trying Apple directly', e);
        return direct(token);
      }
    }
    return _race(what, direct, fallback, token, markDirectDown: markDirectDown);
  });

  /// Asks [direct] first; if it fails or doesn't answer within [_hedge], starts
  /// [fallback] in parallel. Whichever answers first wins and cancels the
  /// other. When [fallback] wins, direct Apple is skipped for [_directDownFor]
  /// so follow-up searches answer without waiting on a stalled edge.
  Future<T> _race<T>(
    String what,
    Future<T> Function(CancellationToken) direct,
    Future<T> Function(CancellationToken) fallback,
    CancellationToken token, {
    bool Function()? markDirectDown,
  }) {
    token.throwIfCancelled();
    final directToken = CancellationToken();
    final fallbackToken = CancellationToken();
    Timer? hedge;

    void cancelAll() {
      hedge?.cancel();
      hedge = null;
      directToken.cancel();
      fallbackToken.cancel();
    }

    final done = CancellableCompleter<T>(token, onCancel: cancelAll);
    var fallbackStarted = false;
    var directDone = false;
    var fallbackDone = false;
    Object? directError;
    StackTrace? directStack;
    Object? fallbackError;
    StackTrace? fallbackStack;

    void failIfBothDone() {
      if (done.isCompleted) return;
      if (!directDone || !fallbackStarted || !fallbackDone) return;
      hedge?.cancel();
      hedge = null;
      final error = directError ?? fallbackError!;
      final stack = directStack ?? fallbackStack!;
      done.completeError(error, stack);
    }

    void startFallback() {
      if (fallbackStarted || done.isCompleted || token.isCancelled) return;
      fallbackStarted = true;
      final merged = token.merge(fallbackToken);
      unawaited(
        Future.sync(() => fallback(merged)).then(
          (value) {
            fallbackDone = true;
            if (done.isCompleted) return;
            hedge?.cancel();
            hedge = null;
            directToken.cancel();
            if (markDirectDown == null || markDirectDown()) {
              _directDownUntil = DateTime.now().add(_directDownFor);
              _log.info('$what: answered via Listenjar fallback; skipping direct Apple for ${_directDownFor.inMinutes}m');
            }
            done.complete(value);
          },
          onError: (Object error, StackTrace stack) {
            fallbackDone = true;
            fallbackError = error;
            fallbackStack = stack;
            failIfBothDone();
          },
        ),
      );
    }

    hedge = Timer(_hedge, startFallback);

    final mergedDirect = token.merge(directToken);
    unawaited(
      Future.sync(() => direct(mergedDirect)).then(
        (value) {
          directDone = true;
          if (done.isCompleted) return;
          hedge?.cancel();
          hedge = null;
          fallbackToken.cancel();
          done.complete(value);
        },
        onError: (Object error, StackTrace stack) {
          directDone = true;
          directError = error;
          directStack = stack;
          if (done.isCompleted || token.isCancelled) return;
          hedge?.cancel();
          hedge = null;
          if (!fallbackStarted) {
            startFallback();
          } else {
            failIfBothDone();
          }
        },
      ),
    );

    return done.future;
  }

  /// Fetches [url] straight from Apple, retrying once on a fast connection
  /// reset (such as a dead keep-alive socket) after dropping idle connections.
  Future<Map<String, Object?>> _getDirect(Uri url, CancellationToken token) async {
    final watch = Stopwatch()..start();
    try {
      return await _getJson(url, const {}, token, label: 'Apple’s podcast directory', timeout: net.silence);
    } on CancelledException {
      rethrow;
    } catch (e) {
      if (e is TimeoutException || e is _StatusException || !net.unreachable(e) || watch.elapsed > const Duration(seconds: 1)) rethrow;
      net.closeIdle(_http);
      return _getJson(url, const {}, token, label: 'Apple’s podcast directory', timeout: net.silence);
    }
  }

  Future<Map<String, Object?>> _getFallback(String path, Map<String, String> query, CancellationToken token) {
    final url = _fallback.resolve(path).replace(queryParameters: query);
    return _getJson(url, const {HttpHeaders.acceptHeader: 'application/json'}, token, label: 'Listenjar’s directory fallback');
  }

  Future<Map<String, Object?>> _getJson(
    Uri url,
    Map<String, String> headers,
    CancellationToken token, {
    required String label,
    Duration? timeout,
  }) async {
    final response = await net.get(_http, url, headers, token, timeout: timeout);
    if (response.statusCode != HttpStatus.ok) {
      unawaited(response.listen((_) {}).cancel());
      throw _StatusException('$label answered HTTP ${response.statusCode}', url);
    }
    final body = await net.audible(_http, response).transform(utf8.decoder).join().asCancellable(token);
    return jsonDecode(body) as Map<String, Object?>;
  }

  List<_Found> _results(Map<String, Object?> json) => [
    for (final r in (json['results'] as List?) ?? const [])
      if (r case {'feedUrl': final String feed, 'collectionName': final String title} when feed.isNotEmpty)
        _Found(
          '${r['collectionId']}',
          title: title,
          author: r['artistName'] as String? ?? '',
          feedUrl: feed,
          artworkUrl: r['artworkUrl600'] as String? ?? r['artworkUrl100'] as String?,
          genre: r['primaryGenreName'] as String?,
          episodeCount: r['trackCount'] as int?,
        ),
  ];

  void close() => _http.close(force: true);
}

final class _StatusException extends HttpException {
  const _StatusException(super.message, Uri uri) : super(uri: uri);
}

final class _Found extends DirectoryPodcast {
  const _Found(
    this._id, {
    required super.title,
    required super.author,
    required super.feedUrl,
    required super.artworkUrl,
    required super.genre,
    required super.episodeCount,
  });
  final String _id;
}
