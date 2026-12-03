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
// the file's segment index (sidx) names, are fetched before libmpv asks.
//
// A podcast's video file ([StreamServer.share]): the sound's player and the
// picture's read the same file, a little apart, and this fetches it once.
//
// Where the network fails on the way, this asks again from where it was.
// libmpv can't: it would hear only that its own connection, to here, ended.
// Once this gives up, [StreamServer.failure] says why.
import 'dart:async';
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
  final _served = <int, _Served>{};

  /// A URL that plays [stream] until [token] is cancelled, with the segment
  /// at [from], where playing starts, fetched ahead. A stream the media
  /// server refuses (its link expired, or the device moved to another
  /// network) goes on, unnoticed by libmpv, with the one [renew] looks up.
  Future<Uri> serve(
    RemoteStream stream,
    CancellationToken token, {
    required Duration from,
    required Future<RemoteStream> Function() renew,
  }) async {
    final length = await transfer.mediaLength(_http, stream, token);
    final contentType = stream.format.mime_type.split(';').first;
    final served = _Stream(_http, stream, length, contentType, token, renew);
    final ahead = served.ahead(from);
    ahead.ignore();
    return _serve(served, switch (contentType) {
      'audio/webm' || 'video/webm' => 'webm',
      'video/mp4' => 'mp4',
      _ => 'm4a',
    });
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
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    void close() {
      _served.remove(server.port);
      // Its requests end with the token.
      unawaited(server.close());
    }

    if (served.token.isCancelled) close();
    served.token.throwIfCancelled();
    _served[server.port] = served;
    CancellableCompleter<void>(served.token, onCancel: close).future.ignore();
    server.listen((request) => unawaited(_handle(served, request)));
    return Uri(scheme: 'http', host: server.address.address, port: server.port, path: '/stream.$extension');
  }

  /// In a browser the page's service worker stands where the loopback
  /// listener does (web/stream_host.dart): the browser's player asks it for
  /// ranges of a URL on the page's own origin, and it asks here.
  Future<Uri> _serveInPage(_Served served, String extension) async {
    served.token.throwIfCancelled();
    final (key, url) = await host.serveStream(extension, (method, range) async => _answer(served, method, range));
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
              served.failure = e;
              _log.warning('Fetching a stream failed', e, stack);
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

abstract base class _Served {
  int get length;
  String get contentType;
  CancellationToken get token;
  Stream<List<int>> bytes(int start, int end);

  /// Why the last of it asked for couldn't be fetched; null once more comes.
  Object? failure;
}

/// Bytes fetched before libmpv asks for them.
typedef _Block = ({int start, int end, Future<Uint8List> bytes});

/// A YouTube stream.
final class _Stream extends _Served {
  _Stream(this._http, this._stream, this.length, this.contentType, this.token, this._renewed);

  final HttpClient _http;
  RemoteStream _stream;
  final Future<RemoteStream> Function() _renewed;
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

  /// A renewal under way, and when the last one started.
  Future<void>? _renewing;
  DateTime? _lastRenewed;
  static const _renewEvery = Duration(minutes: 1);

  /// Nothing came since the last one. A device that moves from network to
  /// network needs one at each; a stream that's refused for good, none.
  bool _refused = false;

  /// How long to wait for libmpv to seek before fetching what follows the
  /// file's first bytes.
  static const _seekWait = Duration(milliseconds: 250);

  void _block(int start, int end, Future<Uint8List> bytes) {
    bytes.ignore();
    _blocks.add((start: start, end: end, bytes: bytes));
  }

  /// Fetches the file's start, and its segment at [from].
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
    _block(0, index.end + 1, head);
    if (fetched > index.end + 1) _block(index.end + 1, fetched, all.then((bytes) => Uint8List.sublistView(bytes, index.end + 1)));
    if (!_seeks || contentType.endsWith('webm')) return;
    final sidx = _parseSidx(ByteData.sublistView(await traced(_log, 'segment index', () => head), index.start, index.end + 1));
    if (sidx == null) return;
    var offset = index.end + 1 + sidx.firstOffset;
    var at = 0.0;
    for (final (size, duration) in sidx.segments) {
      at += duration / sidx.timescale;
      if (at * 1000 > from.inMilliseconds) {
        if (offset + size <= length) _block(offset, offset + size, transfer.fetchRange(_http, _stream, offset, offset + size, length, token));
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
      try {
        await for (final chunk in transfer.streamRange(_http, stream, at, until, length, token)) {
          at += chunk.length;
          tries.got();
          _refused = false;
          yield chunk;
        }
      } on MediaUnavailable {
        try {
          await _renew(stream);
        } catch (e, stack) {
          await tries.again(e, stack, 'Renewing the stream');
        }
      } catch (e, stack) {
        await tries.again(e, stack, 'Fetching from $at');
      }
    }
  }

  /// Goes on with the same rendition, looked up afresh, after the media
  /// server [refused] its stream; not again soon after.
  Future<void> _renew(RemoteStream refused) {
    if (!identical(_stream, refused)) return Future.value();
    return _renewing ??= () async {
      final last = _lastRenewed;
      if (_refused && last != null && DateTime.now().difference(last) < _renewEvery) throw const MediaUnavailable();
      final stream = await traced(_log, 'renew stream', _renewed);
      _lastRenewed = DateTime.now();
      _refused = true;
      if (stream.identity != refused.identity) throw const MediaUnavailable();
      _stream = stream;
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
