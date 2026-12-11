// Apple Podcasts' transcripts, on a Mac. Apple's catalog finds an episode by
// its show's Apple id and its guid, and its transcript beside it, with the
// media token Apple's own Podcasts app gets (AppleTranscripts.swift; macOS
// only: iOS's is private). Apple transcribed its own copy of the episode,
// whose ads may not be the ones that play here: the Shazam signature Apple
// publishes with each transcript finds where each stretch of what plays is
// in Apple's copy.
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io' hide Platform;
import 'dart:math' show max, min;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart';

import 'library.dart';
import 'log.dart';
import 'net.dart' as net;
import 'os.dart';
import 'rss.dart' show userAgent;
import 'transcript.dart';
import 'transcripts.dart';

final _log = Logger('apple');

const _channel = MethodChannel('listenjar/apple_transcripts');

/// Finding and lining up Apple's, on a Mac, for [Transcripts]; elsewhere
/// null.
({AppleFinder find, AppleAligner align})? appleTranscripts() => Platform.isMacOS ? (find: _find, align: _align) : null;

final _http = HttpClient()
  ..connectionTimeout = const Duration(seconds: 15)
  ..userAgent = userAgent;

// The token: a JWT good for a month, fetched once a run.

({String token, DateTime expires})? _token;
Future<String>? _fetchingToken;

Future<String> _bearer() async {
  if (_token case final t? when t.expires.isAfter(DateTime.now().add(const Duration(hours: 1)))) return t.token;
  return _fetchingToken ??= () async {
    try {
      final answer = await _channel.invokeMapMethod<String, Object?>('token');
      final token = answer!['token']! as String;
      final expires = (answer['expires'] as num?)?.toInt() ?? 0;
      _token = (
        token: token,
        expires: expires > 0 ? DateTime.fromMillisecondsSinceEpoch(expires) : DateTime.now().add(const Duration(days: 1)),
      );
      return token;
    } finally {
      _fetchingToken = null;
    }
  }();
}

/// The storefront: the device's region, as the directory's search.
String get _storefront {
  final match = RegExp(r'[_-]([A-Za-z]{2})\b').firstMatch(Platform.localeName);
  return (match?.group(1) ?? 'us').toLowerCase();
}

Future<Map<String, Object?>?> _api(String path, Map<String, String> query, CancellationToken token) async {
  final url = Uri.https('amp-api.podcasts.apple.com', path, query);
  final response = await net.get(_http, url, {
    HttpHeaders.authorizationHeader: 'Bearer ${await _bearer()}',
    HttpHeaders.acceptHeader: 'application/json',
  }, token);
  if (response.statusCode == HttpStatus.notFound) {
    unawaited(response.listen((_) {}).cancel());
    return null;
  }
  if (response.statusCode == HttpStatus.unauthorized) _token = null;
  if (response.statusCode != HttpStatus.ok) {
    unawaited(response.listen((_) {}).cancel());
    throw HttpException('Apple Podcasts answered HTTP ${response.statusCode}', uri: url);
  }
  final body = await net.audible(_http, response).transform(utf8.decoder).join().asCancellable(token);
  return jsonDecode(body) as Map<String, Object?>;
}

// Finding an episode: its show's episodes, newest first, a page at a time,
// until its guid turns up or they're older than it.

final class _Show {
  final ids = <String, String>{};
  String? next = '';
  DateTime? oldest;
}

final _shows = <int, _Show>{};

Future<String?> _episodeId(PodcastEpisode episode, int showId, String storefront, CancellationToken token) async {
  final show = _shows[showId] ??= _Show();
  String? known() => show.ids[episode.guid] ?? (episode.audioUrl == null ? null : show.ids['url ${_bare(episode.audioUrl!)}']);
  if (known() case final id?) return id;
  final published = episode.publishedAt;
  while (show.next != null) {
    // Older than any it lists: it isn't there.
    if (published != null && (show.oldest?.isBefore(published.subtract(const Duration(days: 2))) ?? false)) return null;
    final json = await _api('/v1/catalog/$storefront/podcasts/$showId/episodes', {
      'limit': '300',
      'offset': show.next!.isEmpty ? '0' : Uri.parse(show.next!).queryParameters['offset'] ?? '0',
      'fields[podcast-episodes]': 'guid,assetUrl,releaseDateTime',
    }, token);
    if (json == null) {
      show.next = null;
      break;
    }
    for (final e in (json['data'] as List?) ?? const []) {
      if (e case {'id': final String id, 'attributes': final Map<String, Object?> a}) {
        if (a['guid'] case final String guid) show.ids[guid] = id;
        if (a['assetUrl'] case final String url) show.ids['url ${_bare(url)}'] = id;
        if (DateTime.tryParse(a['releaseDateTime'] as String? ?? '') case final date?) {
          if (show.oldest == null || date.isBefore(show.oldest!)) show.oldest = date;
        }
      }
    }
    show.next = json['next'] as String?;
    if (known() case final id?) return id;
  }
  return known();
}

/// A URL without its query: trackers add their own.
String _bare(String url) => url.split('?').first;

Future<TranscriptTrack?> _find(PodcastEpisode episode, int showId, CancellationToken token) async {
  // The device's storefront, then the US one, which has most.
  for (final storefront in {_storefront, 'us'}) {
    final id = await _episodeId(episode, showId, storefront, token);
    if (id == null) continue;
    final json = await _api('/v1/catalog/$storefront/podcast-episodes/$id/transcripts', {
      'fields': 'ttmlAssetUrls,primaryLanguageTag,textSource',
      'l': 'en-US',
      'with': 'entitlements',
    }, token);
    final a = switch ((json?['data'] as List?)?.firstOrNull) {
      {'attributes': final Map<String, Object?> a} => a,
      _ => null,
    };
    final urls = a?['ttmlAssetUrls'] as Map<String, Object?>?;
    final ttml = urls?['ttml'] as String?;
    if (a == null || ttml == null) return null;
    final language = a['primaryLanguageTag'] as String?;
    return TranscriptTrack(
      key: 'apple:$id',
      source: TranscriptSource.apple,
      url: ttml,
      type: 'application/ttml+xml',
      language: language,
      label: language == null ? 'Transcript' : languageName(language),
      // Apple's own, made by speech recognition, unless the show sent one.
      automatic: a['textSource'] == 'apple',
      signature: urls?['signature'] as String?,
    );
  }
  return null;
}

// Lining up: what plays is probed, 6 s at a time, for where it is in Apple's
// copy. A probe a minute across the episode, nearest what's playing first,
// finds the offset between the two in each stretch; where it changes (an ad
// one has and the other hasn't), probes halve the gap to find where.

const _probe = 6000;
const _grid = 60000;
const _close = 1500;

/// Two offsets this close are one: an MP3's frames, and estimates of VBR.
const _same = 1000;

Future<List<Stretch>?> _align({
  required String signature,
  required String audio,
  required Duration? duration,
  required Duration position,
  required void Function(List<Stretch> stretches) onStretches,
  required CancellationToken token,
}) async {
  final opening = _channel.invokeMapMethod<String, Object?>('alignOpen', {
    'signature': signature,
    'audio': audio,
    'userAgent': userAgent,
  });
  final Map<String, Object?>? opened;
  try {
    opened = await opening.asCancellable(token);
  } on CancelledException {
    // Close the native session if it still finishes opening.
    unawaited(opening.then((o) {
      if (o?['id'] case final int id) return _channel.invokeMethod<void>('alignClose', {'id': id});
    }).catchError((_) {}));
    rethrow;
  }
  final id = opened!['id']! as int;
  final watch = Stopwatch()..start();
  try {
    final seconds = (opened['duration'] as num?)?.toDouble();
    final end = seconds != null ? (seconds * 1000).round() : duration?.inMilliseconds;
    if (end == null || end < _probe * 2) return null;
    final last = end - _probe - 1000;
    final sigSeconds = (opened['signatureDuration'] as num?)?.toDouble();
    final sigEnd = sigSeconds != null && sigSeconds > 0 ? (sigSeconds * 1000).round() : null;

    // Player ms → Apple's minus the player's, or null where it isn't Apple's.
    final offsets = SplayTreeMap<int, int?>();
    Future<void> probe(Iterable<int> times) async {
      final todo = [
        for (final t in {for (final t in times) t.clamp(0, last)})
          if (!offsets.containsKey(t)) t,
      ];
      if (todo.isEmpty) return;
      final answers = await _channel.invokeListMethod<Object?>('alignProbe', {
        'id': id,
        'at': [for (final t in todo) t / 1000],
        'length': _probe / 1000,
      }).asCancellable(token);
      for (final (i, a) in answers!.indexed) {
        if (a case {'at': final num at, 'reference': final Object? reference}) {
          offsets[todo[i]] = reference is num ? (reference * 1000).round() - (at * 1000).round() : null;
        }
      }
    }

    bool same(int? a, int? b) => a != null && b != null && (a - b).abs() <= _same;
    int beside(int t) => t + 20000 <= last ? t + 20000 : t >= 20000 ? t - 20000 : (t == 0 ? last : 0);

    // What's said now, first — and past a typical pre-roll/mid-roll ad in the
    // same round trip so an ad at `now` doesn't hold back the first stretches.
    final now = position.inMilliseconds.clamp(0, last);
    final near = beside(now);
    final ahead = now + 110000 <= last ? (now + 90000, now + 110000) : null;
    await probe([now, near, if (ahead != null) ...[ahead.$1, ahead.$2]]);
    // Both agreeing: one alone may be a jingle Apple's copy has elsewhere.
    var emitted = false;
    final (a, b) = (offsets[now], offsets[near]);
    if (same(a, b)) {
      onStretches([(player: 0, reference: a!, length: end)]);
      emitted = true;
    } else if (ahead != null && same(offsets[ahead.$1], offsets[ahead.$2])) {
      final s = _stretches(offsets, end, same);
      if (s.isNotEmpty) {
        onStretches(s);
        emitted = true;
      }
    }

    // Same length as Apple's copy and ~0 ms offset so far: spot-check across
    // the episode in one round trip and skip the minute grid when it's static.
    if (sigEnd != null && (end - sigEnd).abs() <= 2000 && end > _grid * 6 &&
        a != null && a.abs() <= _same &&
        offsets.values.every((o) => same(o, a))) {
      final checks = now > 60000
        ? [5000, (last * 0.35).round(), (last * 0.65).round(), (last * 0.92).round()]
        : [(last * 0.2).round(), (last * 0.45).round(), (last * 0.7).round(), (last * 0.92).round()];
      await probe(checks);
      if (offsets.values.every((o) => same(o, a))) {
        final found = _stretches(offsets, end, same);
        if (found.isNotEmpty) onStretches(found);
        _log.fine(
          'aligned (static) in ${watch.elapsed.inMilliseconds} ms, ${offsets.length} probes: '
          '${[for (final s in found) '${s.player ~/ 1000}–${(s.player + s.length) ~/ 1000} s ${s.reference - s.player > 0 ? '+' : ''}${s.reference - s.player} ms'].join(', ')}',
        );
        return found.isEmpty ? null : found;
      }
    }

    // A probe a minute, outward from now.
    final grid = [for (var t = 0; t <= last; t += _grid) t]
      ..sort((a, b) => ((a - now).abs() + (a < now ? _grid ~/ 2 : 0)).compareTo((b - now).abs() + (b < now ? _grid ~/ 2 : 0)));
    for (var i = 0; i < grid.length;) {
      final step = emitted ? 8 : 4;
      await probe(grid.skip(i).take(step));
      i += step;
      final s = _stretches(offsets, end, same);
      if (s.isNotEmpty) {
        onStretches(s);
        emitted = true;
      }
    }

    // One minute alone at an offset its neighbours haven't may be an ad
    // Apple's copy has elsewhere: it stands if a probe beside it agrees.
    final lone = <int>[];
    final keys = offsets.keys.toList();
    for (final (i, t) in keys.indexed) {
      final o = offsets[t];
      if (o == null) continue;
      final before = i > 0 ? offsets[keys[i - 1]] : null;
      final after = i + 1 < keys.length ? offsets[keys[i + 1]] : null;
      if (!same(o, before) && !same(o, after)) lone.add(t);
    }
    if (lone.isNotEmpty) {
      await probe([for (final t in lone) beside(t)]);
      for (final t in lone) {
        if (!same(offsets[t], offsets[beside(t)])) offsets[t] = null;
      }
    }

    // Where each changes: halve every gap from either side, a round at a time.
    final marks = offsets.keys.toList();
    var searches = <({int target, int yes, int no})>[
      for (var i = 0; i + 1 < marks.length; i++)
        if (!same(offsets[marks[i]], offsets[marks[i + 1]]) && (offsets[marks[i]] != null || offsets[marks[i + 1]] != null)) ...[
          if (offsets[marks[i]] case final x?) (target: x, yes: marks[i], no: marks[i + 1]),
          if (offsets[marks[i + 1]] case final y?) (target: y, yes: marks[i + 1], no: marks[i]),
        ],
    ];
    while (searches.isNotEmpty) {
      final active = [for (final s in searches) if ((s.no - s.yes).abs() > _close) s];
      if (active.isEmpty) break;
      await probe([for (final s in active) (s.yes + s.no) ~/ 2]);
      searches = [
        for (final s in active)
          same(offsets[(s.yes + s.no) ~/ 2], s.target)
            ? (target: s.target, yes: (s.yes + s.no) ~/ 2, no: s.no)
            : (target: s.target, yes: s.yes, no: (s.yes + s.no) ~/ 2),
      ];
      final s = _stretches(offsets, end, same);
      if (s.isNotEmpty) onStretches(s);
    }
    final found = _stretches(offsets, end, same);
    if (found.isNotEmpty) onStretches(found);
    _log.fine(
      'aligned in ${watch.elapsed.inMilliseconds} ms, ${offsets.length} probes: '
      '${[for (final s in found) '${s.player ~/ 1000}–${(s.player + s.length) ~/ 1000} s ${s.reference - s.player > 0 ? '+' : ''}${s.reference - s.player} ms'].join(', ')}',
    );
    return found.isEmpty ? null : found;
  } finally {
    unawaited(_channel.invokeMethod<void>('alignClose', {'id': id}).catchError((_) {}));
  }
}

/// Stretches from what [offsets] found: each run of probes at one offset,
/// from half a probe past the last one before it that wasn't to half a probe
/// past its own last. The first starts at 0 and the last ends at [end] when
/// nothing else was heard before or after them. Apple's copy runs forward,
/// so of runs that would go back in it, the ones most probes heard stand: a
/// jingle at both ends or an ad Apple's copy has elsewhere is heard once or
/// twice, the episode itself everywhere else.
List<Stretch> _stretches(SplayTreeMap<int, int?> offsets, int end, bool Function(int?, int?) same) {
  final runs = <({int first, int last, List<int> offsets, int? before})>[];
  int? previous;
  for (final MapEntry(key: t, value: o) in offsets.entries) {
    if (o != null && runs.isNotEmpty && runs.last.last == previous && same(o, runs.last.offsets.last)) {
      final run = runs.removeLast();
      runs.add((first: run.first, last: t, offsets: [...run.offsets, o], before: run.before));
    } else if (o != null) {
      runs.add((first: t, last: t, offsets: [o], before: previous));
    }
    previous = t;
  }
  int median(List<int> list) => ([...list]..sort())[list.length ~/ 2];
  final medians = [for (final run in runs) median(run.offsets)];
  // The forward chain the most probes heard: for each run, the best chain
  // ending at it.
  final best = List.filled(runs.length, 0);
  final from = List<int?>.filled(runs.length, null);
  for (var j = 0; j < runs.length; j++) {
    best[j] = runs[j].offsets.length;
    for (var i = 0; i < j; i++) {
      final forward = runs[j].first + medians[j] >= runs[i].last + medians[i] - 5000;
      if (forward && best[i] + runs[j].offsets.length > best[j]) {
        best[j] = best[i] + runs[j].offsets.length;
        from[j] = i;
      }
    }
  }
  final kept = <int>{};
  for (int? i = best.isEmpty ? null : best.indexOf(best.reduce(max)); i != null; i = from[i]) {
    kept.add(i);
  }
  final out = <Stretch>[];
  for (final (i, run) in runs.indexed) {
    if (!kept.contains(i)) continue;
    final offset = medians[i];
    final start = run.before == null ? 0 : max(run.before! + _probe ~/ 2, run.first - _probe);
    final after = offsets.keys.where((t) => t > run.last).firstOrNull;
    final stop = i == runs.length - 1 && after == null ? end : min(run.last + _probe + _probe ~/ 2, after == null ? end : after + _probe ~/ 2);
    final begin = out.lastOrNull == null ? start : max(start, out.last.player + out.last.length);
    if (stop <= begin) continue;
    out.add((player: begin, reference: begin + offset, length: stop - begin));
  }
  return out;
}
