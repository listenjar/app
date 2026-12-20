// Serves what plays to libmpv over loopback HTTP, each thing from a listener
// of its own that closes with it. None outlives what it's for: iOS takes the
// sockets of an app it suspends, and Dart hears nothing of it, so one kept for
// later would refuse libmpv from then on ([StreamServer.serves]).
//
// A YouTube stream, sound or picture ([StreamServer.serve]): libmpv asks for
// the rest of the file in one request, which YouTube's media servers send at
// a trickle; this answers it from short ranges fetched ahead (transfer.dart's
// streamRange). It writes with addStream, so the fetching pauses while
// libmpv isn't reading: each open request holds at most a few ranges in
// memory. The file's first bytes and the segment where playing starts, which
// the file's segment index (sidx) names, are fetched before libmpv asks. In
// Apple's browsers, whose player reads every fragment of an MP4 before
// playing any, the file goes as an HLS playlist of those segments instead.
//
// A podcast's video file ([StreamServer.share]): the sound's player and the
// picture's read the same file, a little apart, and this fetches it once.
//
// An HLS stream ([StreamServer.serveHls]): libmpv's FFmpeg HLS client drops its
// TLS socket on every cross-host redirect (such as Flightcast's 302 per chunk),
// paying two cold TLS handshakes per segment. Proxying through Dart's
// [HttpClient] reuses pooled TLS connections across both hosts and prefetches
// upcoming segments ahead of libmpv.
//
// Where the network fails on the way, this asks again from where it was.
// libmpv can't: it would hear only that its own connection, to here, ended.
// Once this gives up, [StreamServer.failure] says why.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'log.dart';
import 'net.dart' as net;
import 'rss.dart' show userAgent;
import 'stream_host.dart' if (dart.library.js_interop) 'web/stream_host.dart' as host;
import 'transfer.dart' as transfer;
import 'youtube.dart';

final _log = Logger('stream');

/// A little longer than the segments of YouTube's sound, about 10 s each,
/// and of its picture, about 5 s.
const _segment = Duration(milliseconds: 10500);

/// Asking again for what the network failed to bring, waiting longer before
/// each try; [got] anything, it starts over.
final class _Tries {
  _Tries(this.token);
  final CancellationToken token;
  int _failed = 0;

  static const _most = 3;

  void got() => _failed = 0;

  /// Waits for the next try after [e]; throws it when it won't pass, or after
  /// too many.
  Future<void> again(Object e, StackTrace stack, String what) async {
    if (!transfer.passing(e) || ++_failed > _most) Error.throwWithStackTrace(e, stack);
    _log.info('$what failed (try $_failed); trying again', e);
    await Future<void>.delayed(Duration(milliseconds: 250 << (_failed - 1))).asCancellable(token);
  }
}

final class StreamServer {
  StreamServer(this._http);

  final HttpClient _http;

  /// What's served, by port: what's playing, and at times what plays after.
  final _served = <int, _Entry>{};

  /// A URL that plays [stream] until [token] is cancelled, with the segment
  /// at [from], where playing starts, fetched ahead. A stream the media
  /// server refuses (its link expired, or the device moved to another
  /// network) goes on, unnoticed by libmpv, with the one [renew] looks up.
  Future<Uri> serve(
    RemoteStream stream,
    CancellationToken token, {
    required Duration from,
    required Future<RemoteStream> Function({required bool fallback}) renew,
  }) async {
    if (stream.segmented) return _serveLive(stream, token, from: from, renew: renew);
    final length = await transfer.mediaLength(_http, stream, token);
    final contentType = stream.format.mime_type.split(';').first;
    final served = _Stream(_http, stream, length, contentType, token, renew);
    final ahead = served.ahead(from);
    ahead.ignore();
    final extension = switch (contentType) {
      'audio/webm' || 'video/webm' => 'webm',
      'video/mp4' => 'mp4',
      _ => 'm4a',
    };
    if (kIsWeb && host.segmentsAsHls) {
      if (await served.playlist('stream.$extension') case final playlist?) {
        return _serveInPage(served, extension, playlist: playlist);
      }
    }
    return _serve(served, extension);
  }

  /// A live stream that has ended, which YouTube hasn't processed yet
  /// ([RemoteStream.segmented]), as a timeline of its segments. A browser
  /// has no player for one, so there it waits for YouTube.
  Future<Uri> _serveLive(
    RemoteStream stream,
    CancellationToken token, {
    required Duration from,
    required Future<RemoteStream> Function({required bool fallback}) renew,
  }) async {
    if (kIsWeb) throw const VideoUnavailable(processingReason);
    final head = await traced(_log, 'live stream length', () => transfer.liveHead(_http, stream, token), describe: (h) => '${h.last + 1} segments');
    final hls = _Hls.live(_http, token, _Relink(_http, stream, renew), head);
    await hls.open(from);
    return _bind(hls, '/timeline.edl', hls.handle);
  }

  /// A URL that plays the file at [url], fetched once however many read it,
  /// until [token] is cancelled; [url] itself, for a host that doesn't send
  /// parts of it.
  Future<Uri> share(Uri url, CancellationToken token) async {
    // A browser's players fetch a publisher's file themselves, as any page
    // that plays it would, and its cache is what they share.
    if (kIsWeb) return url;
    final file = await _Shared.open(_http, url, token);
    return file == null ? url : _serve(file, 'mp4');
  }

  /// A URL that plays the HLS media playlist at [url] through this server's
  /// pooled connections until [token] is cancelled, prefetching ahead of
  /// [from] and keeping recent segments for seeks.
  Future<Uri> serveHls(Uri url, CancellationToken token, {Duration from = Duration.zero}) async {
    if (kIsWeb) return url;
    final hls = _Hls(_http, url, token);
    await hls.open(from);
    return _bind(hls, '/playlist.m3u8', hls.handle);
  }

  /// Why what's served at [url] couldn't be fetched, however often it was
  /// asked for; null when it could, or isn't from here.
  Object? failure(Uri url) => _served[_key(url)]?.failure;

  /// What [url] is served as here: its port, or in a browser, which has no
  /// ports to listen on, the number in its path. Null when it isn't from here.
  static int? _key(Uri url) {
    if (kIsWeb) return host.streamKey(url);
    return url.host == InternetAddress.loopbackIPv4.address ? url.port : null;
  }

  /// Whether libmpv can still ask for [url]: not from here, once the app was
  /// suspended.
  Future<bool> serves(Uri url) async {
    // A browser's player asks the page itself, which is here while it runs.
    if (kIsWeb || url.host != InternetAddress.loopbackIPv4.address || !_served.containsKey(url.port)) return true;
    try {
      (await Socket.connect(url.host, url.port)).destroy();
      return true;
    } on SocketException {
      return false;
    }
  }

  Future<Uri> _serve(_Served served, String extension) async {
    if (kIsWeb) return _serveInPage(served, extension);
    return _bind(served, '/stream.$extension', (request) => _handle(served, request));
  }

  Future<Uri> _bind(_Entry entry, String path, Future<void> Function(HttpRequest) handle) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    void close() {
      _served.remove(server.port);
      // Its requests end with the token.
      unawaited(server.close());
    }

    if (entry.token.isCancelled) close();
    entry.token.throwIfCancelled();
    _served[server.port] = entry;
    CancellableCompleter<void>(entry.token, onCancel: close).future.ignore();
    server.listen((request) => unawaited(handle(request)));
    return Uri(scheme: 'http', host: server.address.address, port: server.port, path: path);
  }

  /// In a browser the page's service worker stands where the loopback
  /// listener does (web/stream_host.dart): the browser's player asks it for
  /// ranges of a URL on the page's own origin, and it asks here. Given a
  /// [playlist] of the file's segments, the URL is the playlist's, beside
  /// the file.
  Future<Uri> _serveInPage(_Served served, String extension, {String? playlist}) async {
    served.token.throwIfCancelled();
    final (key, url) = await host.serveStream(
      playlist == null ? 'stream.$extension' : 'stream.m3u8',
      (file, method, range) async => playlist != null && file.endsWith('.m3u8') ? _list(playlist, method) : _answer(served, method, range),
    );
    void close() {
      _served.remove(key);
      host.closeStream(key);
    }

    _served[key] = served;
    if (served.token.isCancelled) close();
    served.token.throwIfCancelled();
    CancellableCompleter<void>(served.token, onCancel: close).future.ignore();
    return url;
  }

  /// A request for [playlist], answered.
  host.StreamAnswer _list(String playlist, String method) {
    final bytes = utf8.encode(playlist);
    return (
      status: HttpStatus.ok,
      headers: {
        HttpHeaders.contentTypeHeader: 'application/vnd.apple.mpegurl',
        HttpHeaders.contentLengthHeader: '${bytes.length}',
      },
      body: method == 'HEAD' ? null : Stream.value(bytes),
    );
  }

  /// What a request for [range] of [served] is answered with.
  host.StreamAnswer _answer(_Served served, String method, String? range) {
    final total = served.length;
    final (start, end) = range == null ? (0, total) : _range(range, total) ?? (-1, -1);
    if (start < 0) {
      return (
        status: HttpStatus.requestedRangeNotSatisfiable,
        headers: {HttpHeaders.contentRangeHeader: 'bytes */$total'},
        body: null,
      );
    }
    if (method != 'HEAD') _log.finer('$method $start-$end of $total');
    return (
      status: range == null ? HttpStatus.ok : HttpStatus.partialContent,
      headers: {
        HttpHeaders.contentTypeHeader: served.contentType,
        HttpHeaders.acceptRangesHeader: 'bytes',
        HttpHeaders.contentLengthHeader: '${end - start}',
        if (range != null) HttpHeaders.contentRangeHeader: 'bytes $start-${end - 1}/$total',
      },
      body: method == 'HEAD'
        ? null
        : served.bytes(start, end).map((bytes) {
            served.failure = null;
            return bytes;
          }).handleError((Object e, StackTrace stack) {
            if (e is! CancelledException) {
              final repeated = served.failure != null && served.failure.runtimeType == e.runtimeType;
              served.failure = e;
              if (repeated) {
                _log.fine('Fetching a stream failed again', e, stack);
              } else {
                _log.warning('Fetching a stream failed', e, stack);
              }
            }
            Error.throwWithStackTrace(e, stack);
          }),
    );
  }

  Future<void> _handle(_Served served, HttpRequest request) async {
    final response = request.response;
    try {
      final answer = _answer(served, request.method, request.headers.value(HttpHeaders.rangeHeader));
      response.statusCode = answer.status;
      answer.headers.forEach(response.headers.set);
      response.bufferOutput = false;
      if (answer.body case final body?) await response.addStream(body);
    } on CancelledException {
      // Another episode, or the app is closing.
    } on HttpException {
      // libmpv hung up: it seeked, or has enough.
    } on SocketException {
      // The same, noticed while writing.
    } catch (e, stack) {
      if (!identical(e, served.failure)) _log.warning('Streaming failed', e, stack);
    } finally {
      await response.close().then<void>((_) {}, onError: (_) {});
    }
  }
}

abstract base class _Entry {
  CancellationToken get token;

  /// Why the last of it asked for couldn't be fetched; null once more comes.
  Object? failure;
}

abstract base class _Served extends _Entry {
  int get length;
  String get contentType;
  Stream<List<int>> bytes(int start, int end);
}

/// Bytes fetched before libmpv asks for them.
typedef _Block = ({int start, int end, Future<Uint8List> bytes});

/// A YouTube stream.
final class _Stream extends _Served {
  _Stream(this._http, RemoteStream stream, this.length, this.contentType, this.token, Future<RemoteStream> Function({required bool fallback}) renewed)
    : _relink = _Relink(_http, stream, renewed);

  final HttpClient _http;
  final _Relink _relink;
  RemoteStream get _stream => _relink.stream;
  @override
  final int length;
  @override
  final String contentType;
  @override
  final CancellationToken token;

  final _blocks = <_Block>[];

  /// Playing starts here, past the first segment: libmpv reads the file's
  /// start and then seeks.
  bool _seeks = false;

  /// How long to wait for libmpv to seek before fetching what follows the
  /// file's first bytes.
  static const _seekWait = Duration(milliseconds: 250);

  /// How many cached range blocks to keep beside the file's header.
  static const _maxBlocks = 10;

  /// The file's first bytes, through its segment index, once [ahead] asked.
  Future<Uint8List>? _head;

  /// The file's segments as an HLS playlist (RFC 8216), from its segment
  /// index, each a range of [file]: for a player that reads all of a
  /// fragmented MP4 before it plays it (StreamServer.serve). Null for a
  /// file without such an index, or when its first bytes didn't come.
  Future<String?> playlist(String file) async {
    final (head, init, index) = (_head, _stream.format.init_range, _stream.format.index_range);
    if (head == null || init == null || index == null || !contentType.endsWith('/mp4')) return null;
    final Uint8List bytes;
    try {
      bytes = await head;
    } catch (e) {
      // The file as it is, which the player reads as best it can.
      _log.info('No segment index for a playlist', e);
      return null;
    }
    final sidx = _parseSidx(ByteData.sublistView(bytes, index.start, index.end + 1));
    if (sidx == null) return null;
    final longest = sidx.segments.fold(0, (most, s) => max(most, s.$2));
    final lines = [
      '#EXTM3U',
      // Byte ranges, and a map of the init segment.
      '#EXT-X-VERSION:7',
      '#EXT-X-TARGETDURATION:${(longest / sidx.timescale).ceil()}',
      '#EXT-X-PLAYLIST-TYPE:VOD',
      // Each of YouTube's segments starts at a keyframe.
      '#EXT-X-INDEPENDENT-SEGMENTS',
      '#EXT-X-MAP:URI="$file",BYTERANGE="${init.end + 1}@${init.start}"',
    ];
    var offset = index.end + 1 + sidx.firstOffset;
    for (final (size, duration) in sidx.segments) {
      lines
        ..add('#EXTINF:${(duration / sidx.timescale).toStringAsFixed(6)},')
        ..add('#EXT-X-BYTERANGE:$size@$offset')
        ..add(file);
      offset += size;
    }
    if (offset > length) return null;
    lines.add('#EXT-X-ENDLIST');
    return '${lines.join('\n')}\n';
  }

  void _block(int start, int end, Future<Uint8List> bytes) {
    bytes.ignore();
    _blocks.add((start: start, end: end, bytes: bytes));
    while (_blocks.length > _maxBlocks) {
      final drop = _blocks.indexWhere((b) => b.start > 0);
      if (drop < 0) break;
      _blocks.removeAt(drop);
    }
  }

  /// Fetches the file's start, and its segments at [from].
  Future<void> ahead(Duration from) async {
    final index = _stream.format.index_range;
    final init = _stream.format.init_range;
    if (init == null || index == null || init.start != 0 || index.end >= length) return;
    // From the start, the first segment comes with them. From further on,
    // the media server takes as long to find that part as to answer the
    // first request, so it's told at once, with a byte about there: the
    // bytes run evenly enough with the time.
    final rate = (_stream.format.average_bitrate ?? _stream.format.bitrate) / 8;
    _seeks = from >= _segment;
    final fetched = _seeks ? index.end + 1 : min(index.end + 1 + (rate * _segment.inMilliseconds / 1000).ceil(), length);
    final there = (rate * from.inSeconds).floor();
    if (_seeks && there < length) transfer.fetchRange(_http, _stream, there, there + 1, length, token).ignore();
    final (head, all) = transfer.fetchHead(_http, _stream, index.end + 1, fetched, length, token);
    _head = head;
    _block(0, index.end + 1, head);
    if (fetched > index.end + 1) _block(index.end + 1, fetched, all.then((bytes) => Uint8List.sublistView(bytes, index.end + 1)));
    if (!_seeks || contentType.endsWith('webm')) return;
    final sidx = _parseSidx(ByteData.sublistView(await traced(_log, 'segment index', () => head), index.start, index.end + 1));
    if (sidx == null) return;
    var offset = index.end + 1 + sidx.firstOffset;
    var at = 0.0;
    for (var i = 0; i < sidx.segments.length; i++) {
      final (size, duration) = sidx.segments[i];
      at += duration / sidx.timescale;
      if (at * 1000 > from.inMilliseconds) {
        if (offset + size <= length) {
          _block(offset, offset + size, transfer.fetchRange(_http, _stream, offset, offset + size, length, token));
        }
        // Prefetch the following segment too so the first seek doesn't wait
        // again if playback advances across the segment boundary while opening.
        if (i + 1 < sidx.segments.length) {
          final nextOffset = offset + size;
          final nextSize = sidx.segments[i + 1].$1;
          if (nextOffset + nextSize <= length) {
            _block(nextOffset, nextOffset + nextSize, transfer.fetchRange(_http, _stream, nextOffset, nextOffset + nextSize, length, token));
          }
        }
        return;
      }
      offset += size;
    }
  }

  @override
  Stream<List<int>> bytes(int start, int end) async* {
    final tries = _Tries(token);
    var at = start;
    while (at < end) {
      if (_blocks.where((b) => b.start <= at && at < b.end).firstOrNull case final block?) {
        final Uint8List? bytes = await block.bytes.then((bytes) => bytes, onError: (_) => null);
        if (bytes != null) {
          final until = min(end, block.end);
          yield Uint8List.sublistView(bytes, at - block.start, until - block.start);
          at = until;
          continue;
        }
        // Failed: asked for again, below.
        _blocks.remove(block);
      }
      if (_seeks && start == 0) {
        _seeks = false;
        await Future<void>.delayed(_seekWait);
      }
      final until = _blocks.where((b) => b.start > at && b.start < end).fold(end, (least, b) => min(least, b.start));
      final stream = _stream;
      var chunkStart = at;
      final cached = BytesBuilder(copy: false);
      try {
        await for (final chunk in transfer.streamRange(_http, stream, at, until, length, token)) {
          at += chunk.length;
          tries.got();
          _relink.got();
          cached.add(chunk);
          if (cached.length >= transfer.rangeBytes) {
            _block(chunkStart, at, Future.value(cached.takeBytes()));
            chunkStart = at;
          }
          yield chunk;
        }
        if (cached.isNotEmpty) _block(chunkStart, at, Future.value(cached.takeBytes()));
      } on MediaUnavailable {
        if (cached.isNotEmpty) _block(chunkStart, at, Future.value(cached.takeBytes()));
        try {
          await _relink.renew(stream);
        } catch (e, stack) {
          await tries.again(e, stack, 'Renewing the stream');
        }
      } catch (e, stack) {
        if (cached.isNotEmpty) _block(chunkStart, at, Future.value(cached.takeBytes()));
        await tries.again(e, stack, 'Fetching from $at');
      }
    }
  }
}

/// A YouTube stream, looked up afresh whenever its media server refuses it.
final class _Relink {
  _Relink(this._http, this.stream, this._renewed);

  final HttpClient _http;

  /// The stream as last looked up.
  RemoteStream stream;
  final Future<RemoteStream> Function({required bool fallback}) _renewed;

  /// A renewal under way, and when the last one started.
  Future<void>? _renewing;
  DateTime? _lastRenewed;
  static const _renewEvery = Duration(minutes: 1);

  /// Nothing came since the last one. A device that moves from network to
  /// network needs one at each; a stream that's refused on the primary client
  /// tries the fallback client once before cooling down.
  bool _refused = false;
  bool _fellBack = false;

  /// More came since the last refusal.
  void got() {
    _refused = false;
    _fellBack = false;
  }

  /// Goes on with the same rendition, looked up afresh, after the media
  /// server [refused] its stream: first from the primary client (a stale link
  /// or network switch), then once from the fallback client, then cooling down.
  Future<void> renew(RemoteStream refused) {
    if (!identical(stream, refused)) return Future.value();
    return _renewing ??= () async {
      final last = _lastRenewed;
      if (_refused && _fellBack && last != null && DateTime.now().difference(last) < _renewEvery) throw const MediaUnavailable();
      net.closeIdle(_http);
      final fallback = _refused && !_fellBack;
      final RemoteStream stream;
      try {
        stream = await traced(_log, fallback ? 'renew stream with fallback' : 'renew stream', () => _renewed(fallback: fallback));
      } on SignInRequired {
        if (!fallback) rethrow;
        _lastRenewed = DateTime.now();
        _fellBack = true;
        throw const MediaUnavailable();
      }
      _lastRenewed = DateTime.now();
      _refused = true;
      if (fallback) _fellBack = true;
      if (stream.identity != refused.identity) throw const MediaUnavailable();
      this.stream = stream;
    }().whenComplete(() => _renewing = null);
  }
}

/// A file on a podcast's host, in parts kept a while for the next to read it.
final class _Shared extends _Served {
  _Shared._(this._http, this._url, this.length, this.contentType, this.token);

  final HttpClient _http;

  /// Where the host's redirects led, so a part isn't counted as a play.
  final Uri _url;
  @override
  final int length;
  @override
  final String contentType;
  @override
  final CancellationToken token;

  static const _part = 1 << 20;

  /// Parts kept: past what either player reads ahead of the other.
  static const _most = 64;
  final _parts = <int, Future<Uint8List>>{};

  static Future<_Shared?> open(HttpClient http, Uri url, CancellationToken token) async {
    final response = await net.get(http, url, const {
      HttpHeaders.userAgentHeader: userAgent,
      HttpHeaders.rangeHeader: 'bytes=0-0',
    }, token);
    // The rest of a file that came whole isn't read.
    unawaited(response.listen((_) {}).cancel());
    final total = RegExp(r'^bytes 0-0/(\d+)$').firstMatch(response.headers.value(HttpHeaders.contentRangeHeader) ?? '')?[1];
    if (response.statusCode != HttpStatus.partialContent || total == null) return null;
    final at = response.redirects.fold(url, (at, redirect) => at.resolveUri(redirect.location));
    return _Shared._(http, at, int.parse(total), response.headers.contentType?.mimeType ?? 'video/mp4', token);
  }

  Future<Uint8List> _get(int part) {
    if (_parts.remove(part) case final kept?) return _parts[part] = kept;
    final bytes = _fetch(part);
    _parts[part] = bytes;
    bytes.then<void>((_) {}, onError: (Object _) {
      if (identical(_parts[part], bytes)) _parts.remove(part);
    });
    while (_parts.length > _most) {
      _parts.remove(_parts.keys.first);
    }
    return bytes;
  }

  Future<Uint8List> _fetch(int part) async {
    final start = part * _part;
    final end = min(start + _part, length);
    transfer.network.begin();
    try {
      final response = await net.get(_http, _url, {
        HttpHeaders.userAgentHeader: userAgent,
        HttpHeaders.rangeHeader: 'bytes=$start-${end - 1}',
      }, token);
      if (response.statusCode != HttpStatus.partialContent) {
        unawaited(response.listen((_) {}).cancel());
        throw transfer.TransferStatusException('podcast video', response.statusCode);
      }
      final bytes = await net.audible(_http, response).fold(BytesBuilder(copy: false), (all, chunk) {
        transfer.network.received(chunk.length);
        return all..add(chunk);
      }).asCancellable(token);
      if (bytes.length != end - start) throw const HttpException('podcast video was truncated');
      return bytes.takeBytes();
    } finally {
      transfer.network.end();
    }
  }

  @override
  Stream<List<int>> bytes(int start, int end) async* {
    final tries = _Tries(token);
    var at = start;
    while (at < end) {
      final part = at ~/ _part;
      final got = _get(part);
      if ((part + 1) * _part < end) _get(part + 1).ignore();
      final Uint8List bytes;
      try {
        bytes = await got;
      } catch (e, stack) {
        await tries.again(e, stack, 'Fetching part $part');
        continue;
      }
      tries.got();
      final until = min(end, (part + 1) * _part);
      yield Uint8List.sublistView(bytes, at - part * _part, until - part * _part);
      at = until;
    }
  }
}

typedef _Segment = ({Uint8List bytes, String contentType});

/// An HLS media playlist, or the segments of a YouTube live stream that has
/// ended ([_Hls.live]), proxied over loopback so Dart's [HttpClient] reuses
/// persistent TLS connections across redirects and prefetches segments ahead
/// of libmpv.
final class _Hls extends _Entry {
  _Hls(this._http, Uri this._url, this.token) : _relink = null;

  /// The segments of a YouTube live stream that has ended, numbered from 0 to
  /// [head]'s last: each is a whole MP4 of about 5 s (its own `ftyp` and
  /// `moov`, then `moof` and `mdat`), timed from the stream's start.
  ///
  /// libmpv plays them as an mpv EDL timeline in DASH mode, which opens each
  /// segment as a file of its own and seeks by opening the one at that time.
  /// Not as HLS: after a seek, the FFmpeg it's built with (6.0) carries on
  /// reading MP4 segments where the last one left off, and stalls.
  _Hls.live(this._http, this.token, _Relink this._relink, ({int last, Duration at}) head) : _url = null {
    _durations = List.filled(head.last + 1, head.at.inMicroseconds / head.last / Duration.microsecondsPerSecond);
    _ended = true;
    _relinked();
  }

  /// The timeline of a live stream's segments, at this server's [origin].
  Uint8List _timeline(String origin) {
    final text = StringBuffer('# mpv EDL v0\n!mp4_dash\n');
    for (final (i, length) in _durations.indexed) {
      final url = '$origin/seg/$i.mp4';
      text.writeln('%${url.length}%$url,length=${length.toStringAsFixed(6)}');
    }
    return Uint8List.fromList(utf8.encode(text.toString()));
  }

  final HttpClient _http;

  /// The playlist proxied; null for a live stream's, made here.
  final Uri? _url;
  @override
  final CancellationToken token;

  /// The live stream whose segments these are.
  final _Relink? _relink;

  static final _uriAttr = RegExp(r'URI="([^"]+)"');
  static final _extPattern = RegExp(r'\.([a-zA-Z0-9]{1,5})$');
  static const _maxCacheBytes = 24 << 20;
  static const _maxCacheEntries = 16;

  Uint8List _playlist = Uint8List(0);
  List<Uri> _segments = const [];
  List<double> _durations = const [];
  List<Uri> _resources = const [];
  bool _byteRange = false;
  bool _ended = false;
  Duration _from = Duration.zero;

  final _cache = <int, Future<_Segment>>{};
  final _sizes = <int, int>{};
  int _cachedBytes = 0;
  final _resourceCache = <int, Future<_Segment>>{};

  Future<void> open(Duration from) async {
    _from = from;
    if (_url != null) await _refresh();
    if (!_byteRange && _segments.isNotEmpty) {
      var at = 0.0;
      var start = 0;
      final target = from.inMicroseconds / Duration.microsecondsPerSecond;
      for (var i = 0; i < _durations.length; i++) {
        if (at + _durations[i] > target) {
          start = i;
          break;
        }
        at += _durations[i];
        start = i;
      }
      _getSegment(start).ignore();
      if (start + 1 < _segments.length) _getSegment(start + 1).ignore();
    }
    if (_resources.isNotEmpty) _getResource(0).ignore();
  }

  Future<void> _refresh() async {
    final tries = _Tries(token);
    while (true) {
      try {
        final url = _url!;
        final response = await net.get(_http, url, const {HttpHeaders.userAgentHeader: userAgent}, token);
        if (response.statusCode != HttpStatus.ok) {
          unawaited(response.listen((_) {}).cancel());
          throw transfer.TransferStatusException('HLS playlist', response.statusCode);
        }
        final text = await net.audible(_http, response).transform(const Utf8Decoder(allowMalformed: true)).join().asCancellable(token);
        final base = response.redirects.fold(url, (at, redirect) => at.resolveUri(redirect.location));
        _rewrite(text, base);
        failure = null;
        return;
      } catch (e, stack) {
        if (e is! CancelledException) failure = e;
        await tries.again(e, stack, 'Fetching HLS playlist');
      }
    }
  }

  void _rewrite(String text, Uri base) {
    final segments = <Uri>[];
    final durations = <double>[];
    final resources = <Uri>[];
    var byteRange = false;
    var ended = false;
    var pendingDuration = 0.0;
    final out = StringBuffer();
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      if (line.isEmpty) {
        out.writeln();
        continue;
      }
      if (!line.startsWith('#')) {
        final target = base.resolve(line);
        final i = segments.length;
        segments.add(target);
        durations.add(pendingDuration);
        pendingDuration = 0.0;
        final ext = _extPattern.firstMatch(target.path)?[0] ?? '.ts';
        out.writeln('/seg/$i$ext');
        continue;
      }
      if (line.startsWith('#EXTINF:')) {
        pendingDuration = double.tryParse(line.substring(8).split(',').first.trim()) ?? 0.0;
        out.writeln(line);
      } else if (line.startsWith('#EXT-X-BYTERANGE:')) {
        byteRange = true;
        out.writeln(line);
      } else if (line == '#EXT-X-ENDLIST') {
        ended = true;
        out.writeln(line);
      } else if (line.contains('URI="')) {
        out.writeln(line.replaceAllMapped(_uriAttr, (m) {
          final r = resources.length;
          resources.add(base.resolve(m[1]!));
          return 'URI="/res/$r"';
        }));
      } else {
        out.writeln(line);
      }
    }
    _segments = segments;
    _durations = durations;
    _resources = resources;
    _byteRange = byteRange;
    _ended = ended;
    _playlist = Uint8List.fromList(utf8.encode(out.toString()));
  }

  /// A live stream's segments at its link as last looked up.
  void _relinked() {
    final url = _relink!.stream.url;
    _segments = [
      for (var i = 0; i < _durations.length; i++) url.replace(queryParameters: {...url.queryParametersAll, 'sq': '$i'}),
    ];
  }

  Future<_Segment> _getSegment(int index) {
    if (_cache.remove(index) case final kept?) return _cache[index] = kept;
    final pending = _fetch(() => _segments[index], 'HLS segment $index', meter: true);
    _cache[index] = pending;
    pending.then(
      (seg) {
        if (!identical(_cache[index], pending)) return;
        _sizes[index] = seg.bytes.length;
        _cachedBytes += seg.bytes.length;
        _evict();
      },
      onError: (Object _) {
        if (identical(_cache[index], pending)) _cache.remove(index);
      },
    );
    _evict();
    return pending;
  }

  void _evict() {
    while (_cache.length > _maxCacheEntries || (_cachedBytes > _maxCacheBytes && _cache.length > 2)) {
      final oldest = _cache.keys.first;
      _cache.remove(oldest);
      _cachedBytes -= _sizes.remove(oldest) ?? 0;
    }
  }

  Future<_Segment> _getResource(int index) =>
    _resourceCache[index] ??= _fetch(() => _resources[index], 'HLS resource $index', meter: false)..then<void>((_) {}, onError: (Object _) {
      _resourceCache.remove(index);
    });

  Future<_Segment> _fetch(Uri Function() url, String what, {required bool meter}) async {
    final tries = _Tries(token);
    while (true) {
      if (meter) transfer.network.begin();
      final live = _relink?.stream;
      try {
        final response = await net.get(
          _http,
          url(),
          live == null ? const {HttpHeaders.userAgentHeader: userAgent} : transfer.mediaHeaders(live),
          token,
        );
        if (response.statusCode != HttpStatus.ok && response.statusCode != HttpStatus.partialContent) {
          unawaited(response.listen((_) {}).cancel());
          if (live != null && response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
          throw transfer.TransferStatusException(what, response.statusCode);
        }
        final expected = response.contentLength;
        final builder = BytesBuilder(copy: false);
        final done = Completer<void>();
        final subscription = net.audible(_http, response).listen(
          (chunk) {
            if (meter) transfer.network.received(chunk.length);
            builder.add(chunk);
          },
          onError: done.completeError,
          onDone: () => done.isCompleted ? null : done.complete(),
          cancelOnError: true,
        );
        try {
          await done.future.asCancellable(token);
        } finally {
          await subscription.cancel();
        }
        final bytes = builder.takeBytes();
        if (expected >= 0 && bytes.length != expected) throw HttpException('$what was truncated');
        failure = null;
        _relink?.got();
        return (bytes: bytes, contentType: response.headers.contentType?.mimeType ?? 'video/mp2t');
      } on MediaUnavailable catch (e) {
        // The live stream's link expired, or the device moved to another
        // network: its segments go on at the one looked up now, until
        // [_Relink] gives up.
        failure = e;
        try {
          await _relink!.renew(live!);
          _relinked();
        } catch (e, stack) {
          if (e is! CancelledException) failure = e;
          await tries.again(e, stack, 'Renewing the live stream');
        }
      } catch (e, stack) {
        if (e is! CancelledException) failure = e;
        await tries.again(e, stack, 'Fetching $what');
      } finally {
        if (meter) transfer.network.end();
      }
    }
  }

  Future<void> _proxyRange(Uri target, String? range, HttpRequest request) async {
    final response = request.response;
    final tries = _Tries(token);
    while (true) {
      transfer.network.begin();
      try {
        final upstream = await net.get(_http, target, {
          HttpHeaders.userAgentHeader: userAgent,
          HttpHeaders.rangeHeader: ?range,
        }, token);
        if (upstream.statusCode != HttpStatus.ok && upstream.statusCode != HttpStatus.partialContent) {
          unawaited(upstream.listen((_) {}).cancel());
          throw transfer.TransferStatusException('HLS range', upstream.statusCode);
        }
        response.statusCode = upstream.statusCode;
        response.headers.set(HttpHeaders.contentTypeHeader, upstream.headers.contentType?.mimeType ?? 'video/mp2t');
        if (upstream.headers.value(HttpHeaders.contentRangeHeader) case final cr?) {
          response.headers.set(HttpHeaders.contentRangeHeader, cr);
        }
        if (upstream.contentLength >= 0) response.headers.set(HttpHeaders.contentLengthHeader, '${upstream.contentLength}');
        response.bufferOutput = false;
        if (request.method == 'HEAD') {
          unawaited(upstream.listen((_) {}).cancel());
        } else {
          final controller = StreamController<List<int>>();
          final subscription = net.audible(_http, upstream).listen(
            (chunk) {
              transfer.network.received(chunk.length);
              failure = null;
              controller.add(chunk);
            },
            onError: controller.addError,
            onDone: controller.close,
            cancelOnError: true,
          );
          controller
            ..onPause = subscription.pause
            ..onResume = subscription.resume
            ..onCancel = subscription.cancel;
          final cancel = CancellableCompleter<void>(token, onCancel: () {
            if (!controller.isClosed) {
              controller.addError(CancelledException());
              unawaited(controller.close());
            }
          });
          cancel.future.ignore();
          try {
            await response.addStream(controller.stream);
          } finally {
            if (!cancel.isCompleted) cancel.complete();
            await subscription.cancel();
          }
        }
        return;
      } catch (e, stack) {
        if (e is! CancelledException) failure = e;
        await tries.again(e, stack, 'Fetching HLS range');
      } finally {
        transfer.network.end();
      }
    }
  }

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    try {
      if (path == '/playlist.m3u8' && _relink == null) {
        if (!_ended) await _refresh();
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
        response.headers.set(HttpHeaders.contentLengthHeader, '${_playlist.length}');
        if (request.method != 'HEAD') response.add(_playlist);
        return;
      }
      if (path == '/timeline.edl' && _relink != null) {
        final timeline = _timeline(request.requestedUri.origin);
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, 'text/plain; charset=utf-8');
        response.headers.set(HttpHeaders.contentLengthHeader, '${timeline.length}');
        if (request.method != 'HEAD') response.add(timeline);
        return;
      }
      if (path.startsWith('/seg/')) {
        final name = path.substring('/seg/'.length);
        final dot = name.indexOf('.');
        final index = int.tryParse(dot < 0 ? name : name.substring(0, dot));
        if (index == null || index < 0 || index >= _segments.length) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        final range = request.headers.value(HttpHeaders.rangeHeader);
        // A live stream's media servers send a segment whole, and only so.
        if (_relink == null && (range != null || _byteRange)) {
          await _proxyRange(_segments[index], range, request);
          return;
        }
        if (request.method != 'HEAD') {
          if (index + 1 < _segments.length) _getSegment(index + 1).ignore();
          if (index + 2 < _segments.length && (index > 0 || _from < const Duration(seconds: 12))) {
            _getSegment(index + 2).ignore();
          }
        }
        final seg = await _getSegment(index);
        final total = seg.bytes.length;
        final (start, end) = range == null ? (0, total) : _range(range, total) ?? (-1, -1);
        if (start < 0) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
          return;
        }
        response.statusCode = range == null ? HttpStatus.ok : HttpStatus.partialContent;
        response.headers.set(HttpHeaders.contentTypeHeader, seg.contentType);
        response.headers.set(HttpHeaders.contentLengthHeader, '${end - start}');
        if (range != null) response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$total');
        if (request.method != 'HEAD') response.add(Uint8List.sublistView(seg.bytes, start, end));
        return;
      }
      if (path.startsWith('/res/')) {
        final index = int.tryParse(path.substring('/res/'.length));
        if (index == null || index < 0 || index >= _resources.length) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        final res = await _getResource(index);
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, res.contentType);
        response.headers.set(HttpHeaders.contentLengthHeader, '${res.bytes.length}');
        if (request.method != 'HEAD') response.add(res.bytes);
        return;
      }
      response.statusCode = HttpStatus.notFound;
    } on CancelledException {
      // Another episode, quality switch, or app closing.
    } on HttpException {
      // libmpv hung up: it seeked, or has enough.
    } on SocketException {
      // The same, noticed while writing.
    } catch (e, stack) {
      if (!identical(e, failure)) _log.warning('HLS streaming failed', e, stack);
    } finally {
      await response.close().then<void>((_) {}, onError: (_) {});
    }
  }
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
    // In halves: dart2js, Safari's build, has no 64-bit reads.
    firstOffset = box.getUint32(at + 8) * 0x100000000 + box.getUint32(at + 12);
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
