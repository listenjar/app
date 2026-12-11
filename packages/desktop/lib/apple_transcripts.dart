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

Future<void> _align({
  required String signature,
  required String audio,
  required Duration? duration,
  required Duration position,
  required void Function(List<Stretch> stretches) onStretches,
  required CancellationToken token,
}) async {
  final opened = await _channel.invokeMapMethod<String, Object?>('alignOpen', {
    'signature': signature,
    'audio': audio,
    'userAgent': userAgent,
  }).asCancellable(token);
  final id = opened!['id']! as int;
  final watch = Stopwatch()..start();
  try {
    final seconds = (opened['duration'] as num?)?.toDouble();
    final end = seconds != null ? (seconds * 1000).round() : duration?.inMilliseconds;
    if (end == null || end < _probe * 2) return;
    final last = end - _probe - 1000;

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

    // What's said now, first.
    final now = position.inMilliseconds;
    await probe([now, now + 20000]);
    // Both agreeing: one alone may be a jingle Apple's copy has elsewhere.
    final (a, b) = (offsets[now.clamp(0, last)], offsets[(now + 20000).clamp(0, last)]);
    if (same(a, b)) onStretches([(player: 0, reference: a!, length: end)]);

    // A probe a minute, outward from now.
    final grid = [for (var t = 0; t <= last; t += _grid) t]
      ..sort((a, b) => ((a - now).abs() + (a < now ? _grid ~/ 2 : 0)).compareTo((b - now).abs() + (b < now ? _grid ~/ 2 : 0)));
    for (var i = 0; i < grid.length; i += 8) {
      await probe(grid.skip(i).take(8));
      onStretches(_stretches(offsets, end, same));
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
      // Beside it: after it, or before it at the end.
      int beside(int t) => t + 20000 <= last ? t + 20000 : max(t - 20000, 0);
      await probe([for (final t in lone) beside(t)]);
      for (final t in lone) {
        if (!same(offsets[t], offsets[beside(t)])) offsets[t] = null;
      }
    }

    // Where each changes: halve the gap from either side.
    final marks = offsets.keys.toList();
    for (var i = 0; i + 1 < marks.length; i++) {
      final a = offsets[marks[i]];
      final b = offsets[marks[i + 1]];
      if (same(a, b) || a == null && b == null) continue;
      if (a != null) {
        var (yes, no) = (marks[i], marks[i + 1]);
        while (no - yes > _close) {
          final m = (yes + no) ~/ 2;
          await probe([m]);
          if (same(offsets[m], a)) {
            yes = m;
          } else {
            no = m;
          }
        }
      }
      if (b != null) {
        var (no, yes) = (marks[i], marks[i + 1]);
        while (yes - no > _close) {
          final m = (yes + no) ~/ 2;
          await probe([m]);
          if (same(offsets[m], b)) {
            yes = m;
          } else {
            no = m;
          }
        }
      }
      onStretches(_stretches(offsets, end, same));
    }
    final found = _stretches(offsets, end, same);
    _log.fine(
      'aligned in ${watch.elapsed.inMilliseconds} ms, ${offsets.length} probes: '
      '${[for (final s in found) '${s.player ~/ 1000}–${(s.player + s.length) ~/ 1000} s ${s.reference - s.player > 0 ? '+' : ''}${s.reference - s.player} ms'].join(', ')}',
    );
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
