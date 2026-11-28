// Serves the YouTube stream playing to the audio player, from a loopback
// HTTP server. The audio player (AVPlayer, ExoPlayer, libmpv) asks for the
// rest of the file in one request, which YouTube's media servers send at a
// trickle; this answers it from short ranges fetched ahead (transfer.dart's
// streamRange). It writes with addStream, so the fetching pauses while the
// player isn't reading: each open request holds at most a few ranges in
// memory. just_audio's own header proxy reads ahead without that limit.
//
// AVPlayer gets an HLS playlist instead of the file. YouTube's audio is a
// fragmented MP4 that names neither its length nor where its fragments are,
// so AVPlayer reads through the whole file before it plays (and reports
// twice the real duration). The file's segment index (sidx) says both; the
// playlist lists each segment by byte range, so AVPlayer starts after the
// first one, which is fetched while AVPlayer still reads the playlist.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';

import 'log.dart';
import 'transfer.dart' as transfer;
import 'youtube.dart';

final _log = Logger('stream');

/// A little longer than the segments of YouTube's audio, about 10 s each.
const _segment = Duration(milliseconds: 10500);

final class StreamServer {
  StreamServer(this._http);

  final HttpClient _http;
  Future<HttpServer>? _server;

  /// The streams served, by path: the one playing, and at times the one
  /// that plays after it.
  final _served = <String, _Served>{};
  var _count = 0;

  /// A URL that plays [stream] until [token] is cancelled. With [hls], an
  /// HLS playlist of the stream's segments when its index allows, with the
  /// segment at [from], where playing starts, fetched ahead. A stream the
  /// media server refuses (its link expired, or the device moved to another
  /// network) goes on, unnoticed by the player, with the one [renew] looks up.
  Future<Uri> serve(
    MediaStream stream,
    int length,
    String contentType,
    CancellationToken token, {
    required bool hls,
    required Duration from,
    required Future<MediaStream> Function() renew,
  }) async {
    final server = await (_server ??= _start());
    final base = '/${++_count}';
    final media = '$base${contentType == 'audio/webm' ? '.webm' : '.m4a'}';
    final served = _Served(media, stream, length, contentType, token, renew);
    if (hls && contentType == 'audio/mp4') {
      try {
        served.playlist = await _playlist(stream, length, media, from, token);
      } on MediaUnavailable {
        await _renew(served, stream);
        served.playlist = await _playlist(served.stream, length, media, from, token);
      }
    }
    token.throwIfCancelled();
    _served.removeWhere((_, served) => served.token.isCancelled);
    final path = served.playlist == null ? media : '$base.m3u8';
    _served[media] = _served[path] = served;
    return Uri(scheme: 'http', host: server.address.address, port: server.port, path: path);
  }

  Future<HttpServer> _start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) => unawaited(_handle(request)));
    return server;
  }

  /// An HLS playlist of [stream]'s segments; null without an index.
  Future<_Playlist?> _playlist(MediaStream stream, int total, String media, Duration from, CancellationToken token) async {
    final init = stream.format.init_range;
    final index = stream.format.index_range;
    if (init == null || index == null || init.start != 0 || index.end >= total) return null;
    // From the start, the first segment comes with them, to be there before
    // AVPlayer asks for it. From further on, the media server takes as long
    // to find that part as to answer the first request, so it's told at once,
    // with a byte about there: audio's bytes run evenly with its time.
    final rate = (stream.format.average_bitrate ?? stream.format.bitrate) / 8;
    final fromStart = from < _segment;
    final fetched = !fromStart ? index.end + 1 : min(index.end + 1 + (rate * _segment.inMilliseconds / 1000).ceil(), total);
    final there = (rate * from.inSeconds).floor();
    if (!fromStart && there < total) transfer.fetchRange(_http, stream, there, there + 1, total, token).ignore();
    final (head, rest) = await traced(_log, 'segment index', () async {
      final (head, rest) = transfer.fetchHead(_http, stream, index.end + 1, fetched, total, token);
      return (await head, rest);
    });
    final sidx = _parseSidx(ByteData.sublistView(head, index.start, index.end + 1));
    if (sidx == null) {
      _log.warning('Unreadable segment index; AVPlayer reads the whole file');
      return null;
    }
    final (:timescale, :firstOffset, :segments) = sidx;
    var offset = index.end + 1 + firstOffset;
    final lines = <String>[];
    final startAt = from.inMicroseconds / Duration.microsecondsPerSecond;
    var longest = 0.0;
    var at = 0.0;
    (int, int)? first;
    for (final (size, duration) in segments) {
      final seconds = duration / timescale;
      if (seconds > longest) longest = seconds;
      if (at <= startAt) first = (offset, offset + size);
      at += seconds;
      lines
        ..add('#EXTINF:${seconds.toStringAsFixed(3)},')
        ..add('#EXT-X-BYTERANGE:$size@$offset')
        ..add(media.substring(1));
      offset += size;
    }
    if (offset > total) return null;
    final playlist = [
      '#EXTM3U',
      '#EXT-X-VERSION:7',
      '#EXT-X-TARGETDURATION:${longest.ceil()}',
      '#EXT-X-PLAYLIST-TYPE:VOD',
      '#EXT-X-INDEPENDENT-SEGMENTS',
      '#EXT-X-MAP:URI="${media.substring(1)}",BYTERANGE="${init.end + 1}@0"',
      ...lines,
      '#EXT-X-ENDLIST',
      '',
    ].join('\n');
    final (start, end) = first!;
    final bytes = end <= fetched
      ? rest.then((all) => Uint8List.sublistView(all, start, end))
      : transfer.fetchRange(_http, stream, start, end, total, token);
    bytes.ignore();
    return (text: playlist, head: head, first: (start: start, end: end, bytes: bytes));
  }

  Stream<List<int>> _bytes(_Served served, int start, int end) async* {
    final stream = served.stream;
    var at = start;
    try {
      await for (final chunk in transfer.streamRange(_http, stream, at, end, served.length, served.token)) {
        at += chunk.length;
        yield chunk;
      }
      return;
    } on MediaUnavailable {
      await _renew(served, stream);
    }
    yield* transfer.streamRange(_http, served.stream, at, end, served.length, served.token);
  }

  /// Has [served] go on with the same rendition, looked up afresh, after the
  /// media server [refused] its stream; not again soon after.
  Future<void> _renew(_Served served, MediaStream refused) {
    if (!identical(served.stream, refused)) return Future.value();
    return served.renewing ??= () async {
      final last = served.renewed;
      if (last != null && DateTime.now().difference(last) < _renewEvery) throw const MediaUnavailable();
      served.renewed = DateTime.now();
      final stream = await traced(_log, 'renew stream', served.renew);
      if (stream.identity != refused.identity) throw const MediaUnavailable();
      served.stream = stream;
    }().whenComplete(() => served.renewing = null);
  }

  static const _renewEvery = Duration(minutes: 1);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    final served = _served[request.uri.path];
    try {
      if (served == null || served.token.isCancelled) {
        response.statusCode = HttpStatus.notFound;
        return;
      }
      final playlist = served.playlist;
      if (playlist != null && request.uri.path != served.path) {
        response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl', charset: 'utf-8');
        response.write(playlist.text);
        return;
      }
      final total = served.length;
      response.headers
        ..contentType = ContentType.parse(served.contentType)
        ..set(HttpHeaders.acceptRangesHeader, 'bytes');
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final (start, end) = range == null ? (0, total) : _range(range, total) ?? (-1, -1);
      if (start < 0) {
        response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        return;
      }
      if (range != null) {
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$total');
      }
      response.contentLength = end - start;
      if (request.method == 'HEAD') return;
      // FINER: AVPlayer asks for each ~10 s segment on its own.
      _log.finer('${request.method} $start-$end of $total');
      // The initialization segment, already here from writing the playlist.
      if (playlist?.head case final head? when end <= head.length) {
        response.add(Uint8List.sublistView(head, start, end));
        return;
      }
      // The first segment to play, asked for already; failing that, again.
      if (playlist?.first case final first? when start == first.start && end == first.end) {
        if (await first.bytes.then<Uint8List?>((bytes) => bytes, onError: (_) => null) case final bytes?) {
          response.add(bytes);
          return;
        }
      }
      await response.addStream(_bytes(served, start, end));
    } on CancelledException {
      // Another episode, or the app is closing.
    } on HttpException {
      // The player hung up: it seeked, or has enough.
    } on SocketException {
      // The same, noticed while writing.
    } catch (e, stack) {
      _log.warning('Streaming ${request.uri.path} failed', e, stack);
    } finally {
      await response.close().then<void>((_) {}, onError: (_) {});
    }
  }

  Future<void> close() async {
    _served.clear();
    await (await _server)?.close(force: true);
  }
}

/// An HLS playlist, with what was fetched to write it: the file's first bytes
/// (initialization segment and index), and the first segment to play.
typedef _Playlist = ({String text, Uint8List head, ({int start, int end, Future<Uint8List> bytes}) first});

final class _Served {
  _Served(this.path, this.stream, this.length, this.contentType, this.token, this.renew);

  /// The stream's own, beside its playlist's.
  final String path;
  MediaStream stream;
  final int length;
  final String contentType;
  final CancellationToken token;
  final Future<MediaStream> Function() renew;
  _Playlist? playlist;

  /// A renewal under way, and when the last one started.
  Future<void>? renewing;
  DateTime? renewed;
}

/// A segment index box (ISO/IEC 14496-12 `sidx`): the timescale, where the
/// first segment starts after the box, and each segment's size in bytes
/// and duration in timescale units. Null for anything else, or an index of
/// indexes.
({int timescale, int firstOffset, List<(int, int)> segments})? _parseSidx(ByteData box) {
  if (box.lengthInBytes < 32 || box.getUint32(4) != 0x73696478 /* sidx */ ) return null;
  final version = box.getUint8(8);
  final timescale = box.getUint32(16);
  var at = 20;
  final int firstOffset;
  if (version == 0) {
    firstOffset = box.getUint32(at + 4);
    at += 8;
  } else {
    firstOffset = box.getUint64(at + 8);
    at += 16;
  }
  final count = box.getUint16(at + 2);
  at += 4;
  if (timescale == 0 || count == 0 || box.lengthInBytes < at + count * 12) return null;
  final segments = <(int, int)>[];
  for (var i = 0; i < count; i++, at += 12) {
    final reference = box.getUint32(at);
    if (reference >> 31 != 0) return null;
    segments.add((reference & 0x7fffffff, box.getUint32(at + 4)));
  }
  return (timescale: timescale, firstOffset: firstOffset, segments: segments);
}

/// A `Range: bytes=…` header as [start, end) within [total]; null when it
/// can't be satisfied.
(int, int)? _range(String header, int total) {
  final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (match == null) return null;
  final first = int.tryParse(match[1]!);
  final last = int.tryParse(match[2]!);
  final (start, end) = switch ((first, last)) {
    (final a?, final b?) => (a, b + 1),
    (final a?, null) => (a, total),
    // The last b bytes.
    (null, final b?) => (total - b, total),
    _ => (-1, -1),
  };
  if (start < 0 || start >= total || end <= start) return null;
  return (start, end > total ? total : end);
}
