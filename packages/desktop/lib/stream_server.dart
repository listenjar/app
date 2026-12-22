// Serves what plays to libmpv over loopback HTTP, each thing from a listener
// of its own that closes with it. None outlives what it's for: iOS takes the
// sockets of an app it suspends, and Dart hears nothing of it, so one kept for
// later would refuse libmpv from then on ([StreamServer.serves]).
//
// A YouTube stream, sound or picture ([StreamServer.serve]): libmpv asks for
// the rest of the file in one request, which YouTube's media servers send at
// a trickle; this answers it from short ranges fetched ahead, each a [_Block]
// that whoever needs it reads as it comes. It writes with addStream, so the
// fetching pauses while libmpv isn't reading: each open request holds at most
// a few ranges in memory. The file's first bytes and the segment where playing
// starts, which the file's index (an MP4's sidx, a WebM's Cues) names, are
// fetched before libmpv asks. In Apple's browsers, whose player reads every
// fragment of an MP4 before playing any, the file goes as an HLS playlist of
// those segments instead.
//
// Where the listener jumps ([StreamServer.jump]), the segment there is asked
// for at once: libmpv can't, while it waits for the one it was sent to before.
// Connections outlast it. The media servers speak only HTTP/1.1 to Dart, where
// giving up on an answer costs its connection, and the next a TLS handshake,
// which some networks take seconds over: so what's nearly here is let come,
// and while a picture shows a few are kept to spare.
//
// A podcast's video file ([StreamServer.share]): the sound's player and the
// picture's read the same file, a little apart, and this fetches it once.
//
// An HLS stream ([StreamServer.serveHls]): libmpv's FFmpeg HLS client drops its
// TLS socket on every cross-host redirect (such as Flightcast's 302 per chunk),
// paying two cold TLS handshakes per segment. Proxying through Dart's
// [HttpClient] reuses pooled TLS connections across both hosts, and fetches the
// segments that follow before libmpv asks. The one it waits for comes alone,
// and goes to it as it comes.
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
    if (served._pictured) ahead.whenComplete(served.keepSpares).ignore();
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
    return _bind(hls, hls.timed ? '/timeline.edl' : '/playlist.m3u8', hls.handle);
  }

  /// The listener jumps [to] a moment of what's served at [url]: that's
  /// fetched before libmpv asks, and what only led on from where they were
  /// no longer.
  void jump(Uri url, Duration to) => _served[_key(url)]?.jump(to);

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

  /// [StreamServer.jump].
  void jump(Duration to) {}
}

abstract base class _Served extends _Entry {
  int get length;
  String get contentType;
  Stream<List<int>> bytes(int start, int end);
}

/// Part of a YouTube stream, from [start] on: on its way or here, for whoever
/// needs it to read as it comes.
final class _Block {
  _Block(this.start, this.end, this._fetch) {
    _ask();
  }

  final int start;
  final int end;

  /// Fetches it, giving what comes as it comes.
  final Future<void> Function(void Function(List<int> chunk) received, CancellationToken token) _fetch;

  final _chunks = <Uint8List>[];
  int _got = 0;
  int get left => end - start - _got;
  bool get done => left == 0;

  (Object, StackTrace)? _failure;
  final _over = Completer<void>();

  /// Done once it's all here; fails when it won't be.
  Future<void> get over => _over.future;

  /// Done when there's more of it to read, or it failed.
  var _more = Completer<void>();

  /// The requests for it: the first to bring anything goes on alone.
  final _asked = <CancellationToken>[];
  CancellationToken? _bringing;

  /// Nothing of it for this long, or its connection reset, it's asked for
  /// once more: on another, where the first is slow to open or died
  /// unnoticed.
  static const _late = Duration(milliseconds: 400);
  final _since = Stopwatch()..start();
  bool _again = false;

  void _ask() {
    final own = CancellationToken();
    _asked.add(own);
    unawaited(_fetch((chunk) {
      if (_bringing == null) {
        _bringing = own;
        for (final other in _asked) {
          if (!identical(other, own)) other.cancel();
        }
      }
      if (!identical(_bringing, own)) return;
      _chunks.add(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
      _got += chunk.length;
      if (done && !_over.isCompleted) _over.complete();
      _wake();
    }, own).then((_) {}, onError: (Object e, StackTrace stack) {
      _asked.remove(own);
      if (done || _failure != null || (_asked.isNotEmpty && !identical(_bringing, own))) return;
      if (_bringing == null && !_again && transfer.passing(e)) {
        _again = true;
        return _ask();
      }
      _failure = (e, stack);
      if (!_over.isCompleted) _over.completeError(e, stack);
      _wake();
    }));
  }

  void _wake() {
    final more = _more;
    _more = Completer();
    more.complete();
  }

  void cancel() {
    for (final own in [..._asked]) {
      own.cancel();
    }
  }

  /// What's in it from [at] on.
  Stream<Uint8List> read(int at) async* {
    var offset = start;
    for (var i = 0; offset < end; i++) {
      while (i == _chunks.length) {
        if (_failure case (final e, final stack)?) Error.throwWithStackTrace(e, stack);
        if (_bringing != null || _again) {
          await _more.future;
          continue;
        }
        final late = _late - _since.elapsed;
        await _more.future.timeout(late.isNegative ? Duration.zero : late, onTimeout: () {
          if (_bringing != null || _again || _failure != null) return;
          _again = true;
          _ask();
        });
      }
      final chunk = _chunks[i];
      final next = offset + chunk.length;
      if (next > at) yield at > offset ? Uint8List.sublistView(chunk, at - offset) : chunk;
      offset = next;
    }
  }

  /// Its first [length] bytes.
  Future<Uint8List> first(int length) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in read(start)) {
      bytes.add(chunk);
      if (bytes.length >= length) break;
    }
    return Uint8List.sublistView(bytes.takeBytes(), 0, length);
  }
}

/// A request being answered.
final class _Reader {
  _Reader(this.start) : at = start;
  final int start;

  /// Up to where it was given what it asked for, and what it reads now.
  int at;
  _Block? block;

  /// The listener jumped somewhere else: only what it waits for is fetched.
  bool behind = false;

  /// libmpv asked for another part since, so it hung up on this one.
  bool left = false;
}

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

  /// What's here or on its way, as it was asked for.
  final _blocks = <_Block>[];
  final _readers = <_Reader>[];

  /// What was asked for before libmpv did, where playing starts or the
  /// listener last jumped to.
  var _target = <_Block>[];

  /// Playing starts here, past the first segment: libmpv reads the file's
  /// start and then seeks.
  bool _seeks = false;

  /// How long to wait for libmpv to seek before fetching what follows the
  /// file's first bytes.
  static const _seekWait = Duration(milliseconds: 250);

  /// How much to keep beside the file's header.
  static const _keeps = 10 << 20;

  /// How many are on their way at once, for libmpv to read on.
  static const _most = 4;

  /// A quarter of a second's worth: that much on its way at once keeps the
  /// network busy between an answer and the next, and is little for a jump to
  /// wait for or give up on.
  double get _enough => (transfer.network.bitsPerSecond ?? 0) / 8 / 4;

  /// How much [reader] is fetched at a time: less right after a jump, when
  /// the next often comes.
  int _size(_Reader reader) => min(_enough / _most, (reader.at - reader.start) / 2).round().clamp(128 << 10, transfer.rangeBytes);

  /// How long, in seconds, what nobody needs may still take to come: any
  /// more, and it's worth losing its connection.
  static const _nearly = 0.1;

  /// The file's first bytes, through its index, once [ahead] asked.
  Future<Uint8List>? _head;

  /// Its segments, once the index is here ([_indexed]).
  List<_Segment>? _index;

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
    final segments = _sidxSegments(bytes, index.start, index.end + 1);
    if (segments == null || segments.last.end > length) return null;
    final longest = segments.fold(0.0, (most, s) => max(most, s.seconds));
    final lines = [
      '#EXTM3U',
      // Byte ranges, and a map of the init segment.
      '#EXT-X-VERSION:7',
      '#EXT-X-TARGETDURATION:${longest.ceil()}',
      '#EXT-X-PLAYLIST-TYPE:VOD',
      // Each of YouTube's segments starts at a keyframe.
      '#EXT-X-INDEPENDENT-SEGMENTS',
      '#EXT-X-MAP:URI="$file",BYTERANGE="${init.end + 1}@${init.start}"',
      for (final s in segments) ...[
        '#EXTINF:${s.seconds.toStringAsFixed(6)},',
        '#EXT-X-BYTERANGE:${s.end - s.start}@${s.start}',
        file,
      ],
      '#EXT-X-ENDLIST',
    ];
    return '${lines.join('\n')}\n';
  }

  /// Asks for what's from [start] on, up to [end] at most.
  _Block _ask(int start, int end) {
    final next = _blocks.where((b) => b.start > start).fold(end, (least, b) => min(least, b.start));
    late final _Block block;
    block = _Block(start, next, (received, own) => transfer.fetchRange(_http, _stream, start, next, length, token.merge(own), received: received));
    _blocks.add(block);
    // Asked for again by whoever needs it.
    block.over.then<void>((_) {}, onError: (Object _) {
      _blocks.remove(block);
    });
    var kept = _blocks.fold(0, (sum, b) => sum + b.end - b.start);
    _blocks.removeWhere((b) {
      final drop = kept > _keeps && b.start > 0 && b.done;
      if (drop) kept -= b.end - b.start;
      return drop;
    });
    return block;
  }

  _Block? _blockAt(int at) => _blocks.where((b) => b.start <= at && at < b.end).firstOrNull;

  /// The segment at [at], as much of it as one request brings.
  _Block? _askSegment(_Segment segment) =>
    segment.end > length ? null : _blockAt(segment.start) ?? _ask(segment.start, min(segment.end, segment.start + transfer.rangeBytes));

  /// Fetches the file's start, and its segments at [from].
  Future<void> ahead(Duration from) async {
    final index = _stream.format.index_range;
    final init = _stream.format.init_range;
    if (init == null || index == null || init.start != 0 || index.end >= length) return;
    // From the start, the first segment comes with them. From further on,
    // the media server takes as long to find that part as to answer the
    // first request, so it's told at once, with a byte about there: the
    // bytes run evenly enough with the time.
    _seeks = from >= _segment;
    final fetched = _seeks ? index.end + 1 : min(index.end + 1 + (_bytesPerSecond * _segment.inMilliseconds / 1000).ceil(), length);
    final there = (_bytesPerSecond * from.inSeconds).floor();
    if (_seeks && there < length) transfer.fetchRange(_http, _stream, there, there + 1, length, token).ignore();
    final start = _ask(0, fetched);
    _target = [start];
    final head = _head = start.first(index.end + 1);
    final bytes = await traced(_log, 'segment index', () => head);
    final segments = _index = contentType.endsWith('webm')
      ? _cuesSegments(bytes, index.start, index.end + 1, length)
      : _sidxSegments(bytes, index.start, index.end + 1);
    if (!_seeks || segments == null) return;
    // The next one too, so that playing on across them while it opens
    // doesn't wait again.
    final at = _segmentAt(segments, from);
    _target = [start, for (final s in segments.skip(at).take(2)) ?_askSegment(s)];
  }

  /// Keeps connections to spare until [token] is cancelled.
  void keepSpares() {
    final timer = Timer.periodic(_spareEvery, (_) => _spare());
    CancellableCompleter<void>(token, onCancel: timer.cancel).future.ignore();
    _spare();
  }

  bool get _pictured => contentType.startsWith('video/');

  double get _bytesPerSecond => (_stream.format.average_bitrate ?? _stream.format.bitrate) / 8;

  @override
  void jump(Duration to) {
    final segments = _index;
    if (segments == null) return;
    final segment = segments[_segmentAt(segments, to)];
    // Given to libmpv already, which keeps it a while: it reads on.
    var has = false;
    for (final r in _readers) {
      r.behind = r.left || segment.start < r.start || segment.start >= r.at;
      if (!r.behind) has = true;
    }
    _target = [if (!has) ?_askSegment(segment)];
    _tidy();
  }

  /// Connections kept open while a picture shows, for the next jumps: each
  /// takes one for the sound and one for the picture.
  static const _spares = 6;

  /// Sooner than the client, or the media server, closes one that waits.
  static const _spareEvery = Duration(seconds: 40);

  void _spare() {
    if (kIsWeb || token.isCancelled) return;
    for (var i = 0; i < _spares; i++) {
      transfer.fetchRange(_http, _stream, 0, 1, length, token).ignore();
    }
  }

  /// Gives up on what nobody needs any more, unless it's nearly here: that
  /// costs less than its connection.
  void _tidy() {
    bool needed(_Block b) => b.done || _target.contains(b)
      || _readers.any((r) => !r.left && (identical(r.block, b) || (!r.behind && b.end > r.at && b.start < r.at + _most * transfer.rangeBytes)));
    var left = 0;
    var gaveUp = false;
    for (final b in [..._blocks]) {
      if (needed(b) || transfer.network.takes(left += b.left) < _nearly) continue;
      _blocks.remove(b);
      b.cancel();
      gaveUp = true;
    }
    // Others for theirs, before the next jump.
    if (gaveUp && _pictured) _spare();
  }

  /// Asks for what [reader] reads after [block], up to [end].
  void _readOn(_Reader reader, _Block block, int end) {
    if (reader.behind || reader.left) return;
    // The first alone, so that nothing slows the bytes the player waits for,
    // unless they're here in no time; two until it has something to play for
    // a while.
    final size = _size(reader);
    if (reader.at == reader.start && transfer.network.takes(block.left + size) > _nearly) return;
    final most = reader.at - reader.start > _bytesPerSecond * 10 ? (_enough / size).ceil().clamp(2, _most) : 2;
    var at = block.end;
    for (var i = 1; i < most && at < end; i++) {
      at = (_blockAt(at) ?? _ask(at, min(end, at + size))).end;
    }
  }

  @override
  Stream<List<int>> bytes(int start, int end) async* {
    final reader = _Reader(start);
    // libmpv reads one part at a time; a browser may read several.
    if (!kIsWeb) {
      for (final r in _readers) {
        r.left = true;
      }
    }
    _readers.add(reader);
    _tidy();
    final tries = _Tries(token);
    try {
      while (reader.at < end && !reader.left) {
        if (_seeks && start == 0 && _blockAt(reader.at) == null) {
          _seeks = false;
          await Future<void>.delayed(_seekWait);
          continue;
        }
        final block = reader.block = _blockAt(reader.at) ?? _ask(reader.at, min(end, reader.at + _size(reader)));
        if (!_seeks || start > 0) _readOn(reader, block, end);
        final fresh = !block.done;
        final stream = _stream;
        try {
          await for (final chunk in block.read(reader.at)) {
            final wanted = reader.at + chunk.length > end ? Uint8List.sublistView(chunk, 0, end - reader.at) : chunk;
            reader.at += wanted.length;
            if (fresh) {
              tries.got();
              _relink.got();
            }
            yield wanted;
            if (reader.at == end || reader.left) break;
          }
        } on MediaUnavailable {
          try {
            await _relink.renew(stream);
          } catch (e, stack) {
            await tries.again(e, stack, 'Renewing the stream');
          }
        } catch (e, stack) {
          if (token.isCancelled || e is! CancelledException) await tries.again(e, stack, 'Fetching from ${reader.at}');
        }
      }
    } finally {
      _readers.remove(reader);
      _tidy();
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

/// A segment of an HLS stream, or a file it names: on its way or here, for
/// whoever plays it to read as it comes.
final class _Part {
  final own = CancellationToken();

  /// How many read it now.
  int readers = 0;

  final _chunks = <Uint8List>[];
  int got = 0;

  /// How long it is, once its server answered, if that says.
  int? length;

  final _answer = Completer<({String contentType, int? length})>();
  final _over = Completer<void>();
  (Object, StackTrace)? _failure;
  var _more = Completer<void>();

  /// What its server says it is, once it answers.
  Future<({String contentType, int? length})> get answer => _answer.future;

  /// Done once it's all here; fails when it won't be.
  Future<void> get over => _over.future;
  bool get done => _over.isCompleted;

  void answered(String contentType, int length) {
    if (_answer.isCompleted) return;
    if (length >= 0) this.length = length;
    _answer.complete((contentType: contentType, length: this.length));
  }

  void add(Uint8List chunk) {
    _chunks.add(chunk);
    got += chunk.length;
    _wake();
  }

  void finish() {
    _over.complete();
    _wake();
  }

  void fail(Object e, StackTrace stack) {
    _failure = (e, stack);
    if (!_answer.isCompleted) _answer.completeError(e, stack);
    _over.completeError(e, stack);
    _wake();
  }

  void _wake() {
    final more = _more;
    _more = Completer();
    more.complete();
  }

  /// What's in it from [start] on, up to [end] if given.
  Stream<Uint8List> read(int start, int? end) async* {
    var at = 0;
    for (var i = 0; end == null || at < end; i++) {
      while (i == _chunks.length) {
        if (_failure case (final e, final stack)?) {
          // Not thrown: nobody would catch it once the reader has left.
          yield* Stream.error(e, stack);
          return;
        }
        if (done) return;
        await _more.future;
      }
      final chunk = _chunks[i];
      final (from, to) = (max(0, start - at), end == null ? chunk.length : min(chunk.length, end - at));
      if (from < to) yield Uint8List.sublistView(chunk, from, to);
      at += chunk.length;
    }
  }

  Future<Uint8List> whole() async {
    await over;
    final bytes = BytesBuilder(copy: false);
    _chunks.forEach(bytes.add);
    return bytes.takeBytes();
  }
}

/// Something of an HLS stream: what's at [url], or those [bytes] of it.
typedef _Piece = ({Uri url, ({int start, int end})? bytes});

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
  /// libmpv plays them as a [_timeline].
  _Hls.live(this._http, this.token, _Relink this._relink, ({int last, Duration at}) head) : _url = null {
    _durations = List.filled(head.last + 1, head.at.inMicroseconds / head.last / Duration.microsecondsPerSecond);
    _ended = true;
    _relinked();
  }

  /// MP4 segments as an mpv EDL timeline in DASH mode, at this server's
  /// [origin]: libmpv opens each as a file of its own, after what [_map] has
  /// if they have one, and seeks by opening the one at that time. Not as HLS:
  /// after a seek, the FFmpeg it's built with (6.0) carries on reading MP4
  /// segments where the last one left off, to the stream's end.
  ///
  /// A timeline starts at 0 whatever time its first segment says it's at, and
  /// leaves theirs as they are: of a stream that starts at 10 s, as Apple's
  /// tools make them, every position is 10 s on.
  Uint8List _timeline(String origin) {
    final text = StringBuffer('# mpv EDL v0\n!mp4_dash');
    if (_map case final map?) {
      final url = '$origin/res/$map';
      text.write(',init=%${url.length}%$url');
    }
    text.writeln();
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
  static final _bytesAttr = RegExp(r',BYTERANGE="?([0-9@]+)"?');
  static final _extPattern = RegExp(r'\.([a-zA-Z0-9]{1,5})$');
  static const _maxCacheBytes = 24 << 20;
  static const _maxCacheEntries = 16;

  Uint8List _playlist = Uint8List(0);
  List<_Piece> _segments = const [];
  List<double> _durations = const [];
  List<_Piece> _resources = const [];
  bool _ended = false;

  /// Which of [_resources] starts every segment, for MP4s that one
  /// [_timeline] can hold; null for any others.
  int? _map;

  /// Whether libmpv is given a [_timeline].
  bool get timed => _relink != null || _map != null;
  Duration _from = Duration.zero;

  /// The segments here or on their way, the last asked for last.
  final _cache = <int, _Part>{};
  final _resourceCache = <int, _Part>{};

  /// The segment last asked for, which those that follow are fetched after.
  int _at = 0;

  /// The one where the listener last jumped, until libmpv asks for it.
  int? _target;

  /// How long, in seconds, a segment nobody needs may still take to come: any
  /// more, and it's worth losing its connection.
  static const _nearly = 0.5;

  Future<void> open(Duration from) async {
    _from = from;
    if (_url != null) await _refresh();
    jump(from);
    if (_resources.isNotEmpty) _getResource(0);
  }

  @override
  void jump(Duration to) {
    if (_segments.isEmpty) return;
    var at = 0.0;
    var start = 0;
    final target = to.inMicroseconds / Duration.microsecondsPerSecond;
    for (var i = 0; i < _durations.length; i++) {
      start = i;
      if (at + _durations[i] > target) break;
      at += _durations[i];
    }
    _target = start;
    _readOn(start);
  }

  /// Fetches the segment at [index], and the two that follow once it's here:
  /// until then the player waits for it, and they would slow it.
  _Part _readOn(int index) {
    _at = index;
    final part = _getSegment(index);
    _tidy();
    part.over.then<void>((_) {
      if (_at != index || token.isCancelled) return;
      for (var i = index + 1; i <= index + 2 && i < _segments.length; i++) {
        _getSegment(i);
      }
    }, onError: (Object _) {});
    return part;
  }

  /// Gives up on what nobody needs since the listener jumped, unless it's
  /// nearly here.
  void _tidy() {
    for (final MapEntry(key: index, value: part) in [..._cache.entries]) {
      if (part.done || part.readers > 0 || index == _target || (index >= _at && index <= _at + 2)) continue;
      final length = part.length;
      if (length != null && transfer.network.takes(length - part.got) < _nearly) continue;
      _cache.remove(index);
      part.own.cancel();
    }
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
    final segments = <_Piece>[];
    final durations = <double>[];
    final resources = <_Piece>[];
    final maps = <int>[];
    var ended = false;
    // Encrypted, or with times that start again: not for a timeline.
    var plain = true;
    ({int length, int? start})? pendingBytes;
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
        // With no start of its own, it follows the one before.
        final start = pendingBytes?.start ?? (i > 0 && segments[i - 1].url == target ? segments[i - 1].bytes?.end : null) ?? 0;
        segments.add((url: target, bytes: pendingBytes == null ? null : (start: start, end: start + pendingBytes.length)));
        pendingBytes = null;
        if (maps.isEmpty) plain = false;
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
        // Served as a file of its own.
        pendingBytes = _bytes(line.substring('#EXT-X-BYTERANGE:'.length));
      } else if (line == '#EXT-X-ENDLIST') {
        ended = true;
        out.writeln(line);
      } else if (line.contains('URI="')) {
        final bytes = switch (_bytesAttr.firstMatch(line)?[1]) {
          final said? => _bytes(said),
          null => null,
        };
        if (line.startsWith('#EXT-X-MAP:')) maps.add(resources.length);
        if (line.startsWith('#EXT-X-KEY:')) plain = false;
        out.writeln(line.replaceFirst(_bytesAttr, '').replaceAllMapped(_uriAttr, (m) {
          final r = resources.length;
          final start = bytes?.start ?? 0;
          resources.add((url: base.resolve(m[1]!), bytes: bytes == null ? null : (start: start, end: start + bytes.length)));
          return 'URI="/res/$r"';
        }));
      } else {
        if (line == '#EXT-X-DISCONTINUITY') plain = false;
        out.writeln(line);
      }
    }
    _segments = segments;
    _durations = durations;
    _resources = resources;
    _ended = ended;
    _map = plain && ended && maps.length == 1 ? maps.single : null;
    _playlist = Uint8List.fromList(utf8.encode(out.toString()));
  }

  /// An HLS byte range, `length` or `length@start`.
  static ({int length, int? start})? _bytes(String said) {
    final [length, ...start] = said.trim().split('@');
    return switch (int.tryParse(length)) {
      final length? => (length: length, start: start.isEmpty ? null : int.tryParse(start.first)),
      null => null,
    };
  }

  /// A live stream's segments at its link as last looked up.
  void _relinked() {
    final url = _relink!.stream.url;
    _segments = [
      for (var i = 0; i < _durations.length; i++)
        (url: url.replace(queryParameters: {...url.queryParametersAll, 'sq': '$i'}), bytes: null),
    ];
  }

  _Part _getSegment(int index) {
    if (_cache.remove(index) case final kept?) return _cache[index] = kept;
    final part = _cache[index] = _fetch(() => _segments[index], 'HLS segment $index', meter: true);
    part.over.then<void>((_) => _evict(), onError: (Object _) {
      if (identical(_cache[index], part)) _cache.remove(index);
    });
    _evict();
    return part;
  }

  void _evict() {
    var bytes = _cache.values.fold(0, (sum, part) => sum + part.got);
    while (_cache.length > _maxCacheEntries || (bytes > _maxCacheBytes && _cache.length > 2)) {
      bytes -= _cache.remove(_cache.keys.first)!.got;
    }
  }

  _Part _getResource(int index) {
    if (_resourceCache[index] case final kept?) return kept;
    final part = _resourceCache[index] = _fetch(() => _resources[index], 'HLS resource $index', meter: false);
    part.over.then<void>((_) {}, onError: (Object _) {
      _resourceCache.remove(index);
    });
    return part;
  }

  _Part _fetch(_Piece Function() piece, String what, {required bool meter}) {
    final part = _Part();
    part.answer.ignore();
    _bring(part, piece, what, token.merge(part.own), meter: meter).then((_) => part.finish(), onError: part.fail);
    return part;
  }

  Future<void> _bring(_Part part, _Piece Function() piece, String what, CancellationToken token, {required bool meter}) async {
    final tries = _Tries(token);
    while (true) {
      final live = _relink?.stream;
      final (:url, :bytes) = piece();
      try {
        final response = await net.get(
          _http,
          url,
          {
            if (live == null) HttpHeaders.userAgentHeader: userAgent else ...transfer.mediaHeaders(live),
            if (bytes != null) HttpHeaders.rangeHeader: 'bytes=${bytes.start}-${bytes.end - 1}',
          },
          token,
          keeps: true,
        );
        if (response.statusCode != HttpStatus.partialContent && (bytes != null || response.statusCode != HttpStatus.ok)) {
          unawaited(response.listen((_) {}).cancel());
          if (live != null && response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
          throw transfer.TransferStatusException(what, response.statusCode);
        }
        final expected = response.contentLength;
        part.answered(response.headers.contentType?.mimeType ?? 'video/mp2t', expected);
        // It comes from its start again, after a try that failed on the way.
        var at = 0;
        final done = Completer<void>();
        final subscription = net.audible(_http, response).listen(
          (chunk) {
            if (meter) transfer.network.received(chunk.length);
            final had = part.got - at;
            at += chunk.length;
            if (had >= chunk.length) return;
            final bytes = chunk is Uint8List ? chunk : Uint8List.fromList(chunk);
            part.add(had > 0 ? Uint8List.sublistView(bytes, had) : bytes);
          },
          onError: done.completeError,
          onDone: () => done.isCompleted ? null : done.complete(),
          cancelOnError: true,
        );
        if (meter) transfer.network.begin();
        try {
          await done.future.asCancellable(token);
        } finally {
          if (meter) transfer.network.end();
          await subscription.cancel();
        }
        if (expected >= 0 && at != expected) throw HttpException('$what was truncated');
        failure = null;
        _relink?.got();
        return;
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
      }
    }
  }

  Future<void> handle(HttpRequest request) async {
    final response = request.response;
    final path = request.uri.path;
    try {
      if (path == '/playlist.m3u8' && !timed) {
        if (!_ended) await _refresh();
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, 'application/vnd.apple.mpegurl');
        response.headers.set(HttpHeaders.contentLengthHeader, '${_playlist.length}');
        if (request.method != 'HEAD') response.add(_playlist);
        return;
      }
      if (path == '/timeline.edl' && timed) {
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
        if (index == _target) _target = null;
        // Playing starts further on: libmpv reads the first one's start, and
        // then seeks.
        final passing = index == 0 && _from >= const Duration(seconds: 12);
        final part = passing || request.method == 'HEAD' ? _getSegment(index) : _readOn(index);
        part.readers++;
        try {
          final (:contentType, :length) = await part.answer;
          response.headers.set(HttpHeaders.contentTypeHeader, contentType);
          response.bufferOutput = false;
          if (range == null) {
            response.statusCode = HttpStatus.ok;
            if (length != null) response.headers.set(HttpHeaders.contentLengthHeader, '$length');
            if (request.method != 'HEAD') await response.addStream(part.read(0, null));
            return;
          }
          // FFmpeg asks for all of one as a range too, `bytes=0-`.
          final total = length ?? (await part.whole()).length;
          final (start, end) = _range(range, total) ?? (-1, -1);
          if (start < 0) {
            response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
            return;
          }
          response.statusCode = HttpStatus.partialContent;
          response.headers.set(HttpHeaders.contentLengthHeader, '${end - start}');
          response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-${end - 1}/$total');
          if (request.method != 'HEAD') await response.addStream(part.read(start, end));
          return;
        } finally {
          part.readers--;
          _tidy();
        }
      }
      if (path.startsWith('/res/')) {
        final index = int.tryParse(path.substring('/res/'.length));
        if (index == null || index < 0 || index >= _resources.length) {
          response.statusCode = HttpStatus.notFound;
          return;
        }
        final part = _getResource(index);
        final (:contentType, length: _) = await part.answer;
        final bytes = await part.whole();
        response.statusCode = HttpStatus.ok;
        response.headers.set(HttpHeaders.contentTypeHeader, contentType);
        response.headers.set(HttpHeaders.contentLengthHeader, '${bytes.length}');
        if (request.method != 'HEAD') response.add(bytes);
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

/// A part of a file that plays on its own, from a keyframe: its bytes, and
/// when it starts and how long it lasts, in seconds.
typedef _Segment = ({int start, int end, double at, double seconds});

/// Which of [segments] is at [time].
int _segmentAt(List<_Segment> segments, Duration time) {
  final seconds = time.inMicroseconds / Duration.microsecondsPerSecond;
  return max(0, segments.lastIndexWhere((s) => s.at <= seconds));
}

/// The segments an MP4's segment index names: that's between [start] and
/// [end] in the file's first [bytes].
List<_Segment>? _sidxSegments(Uint8List bytes, int start, int end) {
  final sidx = _parseSidx(ByteData.sublistView(bytes, start, end));
  if (sidx == null) return null;
  final segments = <_Segment>[];
  var offset = end + sidx.firstOffset;
  var at = 0.0;
  for (final (size, duration) in sidx.segments) {
    final seconds = duration / sidx.timescale;
    segments.add((start: offset, end: offset + size, at: at, seconds: seconds));
    offset += size;
    at += seconds;
  }
  return segments;
}

/// The clusters a WebM's Cues name: those are between [start] and [end] in
/// the first [bytes] of the file, which is [length] long. Null for anything
/// else.
List<_Segment>? _cuesSegments(Uint8List bytes, int start, int end, int length) {
  final segment = _ebml(bytes, 0, end).where((e) => e.id == 0x18538067).firstOrNull;
  final cues = _ebml(bytes, start, end).where((e) => e.id == 0x1C53BB6B).firstOrNull;
  if (segment == null || cues == null) return null;
  final info = _ebml(bytes, segment.start, start).where((e) => e.id == 0x1549A966).firstOrNull;
  final scale = info == null ? null : _ebml(bytes, info.start, info.end).where((e) => e.id == 0x2AD7B1).firstOrNull;
  // In nanoseconds; a millisecond unless it says.
  final tick = (scale == null ? 1000000 : _ebmlInt(bytes, scale)) / 1e9;
  final starts = <({double at, int offset})>[];
  for (final point in _ebml(bytes, cues.start, cues.end).where((e) => e.id == 0xBB)) {
    final parts = _ebml(bytes, point.start, point.end).toList();
    final time = parts.where((e) => e.id == 0xB3).firstOrNull;
    final track = parts.where((e) => e.id == 0xB7).firstOrNull;
    final cluster = track == null ? null : _ebml(bytes, track.start, track.end).where((e) => e.id == 0xF1).firstOrNull;
    if (time == null || cluster == null) return null;
    starts.add((at: _ebmlInt(bytes, time) * tick, offset: segment.start + _ebmlInt(bytes, cluster)));
  }
  if (starts.isEmpty) return null;
  return [
    for (final (i, s) in starts.indexed)
      if (i + 1 < starts.length)
        (start: s.offset, end: starts[i + 1].offset, at: s.at, seconds: starts[i + 1].at - s.at)
      else
        (start: s.offset, end: length, at: s.at, seconds: 0),
  ];
}

typedef _Element = ({int id, int start, int end});

/// The EBML elements (RFC 8794) of a WebM between [at] and [end]: each one's
/// ID, and where what's in it starts and ends.
Iterable<_Element> _ebml(Uint8List bytes, int at, int end) sync* {
  // How many bytes the number at [at] takes: as many as its first has
  // leading zeros, and one.
  int width(int at) => 9 - bytes[at].bitLength;
  while (at < end) {
    final ids = width(at);
    if (ids > 4 || at + ids >= end) return;
    final sizes = width(at + ids);
    final start = at + ids + sizes;
    if (sizes > 8 || start > end) return;
    final first = bytes[at + ids] & ((1 << (8 - sizes)) - 1);
    final size = _ebmlInt(bytes, (id: 0, start: at + ids + 1, end: start), first);
    yield (id: _ebmlInt(bytes, (id: 0, start: at, end: at + ids)), start: start, end: min(end, start + size));
    at = start + size;
  }
}

/// The number in [element], after [first]. Not by shifting: dart2js, Safari's
/// build, does that in 32 bits.
int _ebmlInt(Uint8List bytes, _Element element, [int first = 0]) {
  var n = first;
  for (var i = element.start; i < element.end; i++) {
    n = n * 256 + bytes[i];
  }
  return n;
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
