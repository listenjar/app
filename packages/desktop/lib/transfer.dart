// Downloading a YouTube stream to this computer in ranges that survive a
// restart; uploads.dart sends it on to R2. Ported from the Listenbox client's Go sync
// engine (crates/sync-engine/download.go): 1 MiB ranges, four at a time, each
// range's SHA-256 journaled once it is on disk, so a resumed download fetches
// only what is missing.
import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'db.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'backups.dart' if (dart.library.js_interop) 'backups_web.dart';
import 'faststart.dart' show rewriteOf;
import 'log.dart';
import 'migrations.dart';
import 'net.dart' as net;
import 'youtube.dart';

final _log = Logger('transfer');

const rangeBytes = 1 << 20;
const _rangeWorkers = 4;

/// A non-2xx answer from a media server or the upload URL.
final class TransferStatusException implements Exception {
  const TransferStatusException(this.what, this.statusCode);
  final String what;
  final int statusCode;
  @override
  String toString() => '$what: HTTP $statusCode';
}

/// A failure of the network on the way, or of a server for a moment, which
/// the next try may not meet: some networks reset connections now and then,
/// in the TLS handshake mostly.
bool passing(Object e) => switch (e) {
  _ when net.unreachable(e) => true,
  TransferStatusException(:final statusCode) => statusCode >= 500,
  InnertubeError(:final cause?) => passing(cause),
  InnertubeError(:final message) => _youTubeServerError.hasMatch(message),
  _ => false,
};

/// YouTube.js's word for a 5xx from YouTube (HTTPClient.ts): its servers
/// failing for a moment, as the next refresh finds.
final _youTubeServerError = RegExp(r'^Request to \S+ failed with status code 5\d\d\b');

/// Deletes [file], unless something deleted it first: the system emptying
/// the caches it was in, say.
Future<void> deleteIfThere(File file) async {
  try {
    await file.delete();
  } on PathNotFoundException {
    // Gone already.
  }
}

/// Progress of one transfer, in bytes.
typedef Progress = void Function(int done, int total);

/// The journal of partial downloads and skipped videos, in SQLite next to the
/// downloads.
final class Journal {
  Journal._(this._db, this.directory);

  final Database _db;

  /// Where partial downloads live until they are uploaded, or moved where
  /// they play from: [scratch]'s folder for [name] (backups.dart).
  final Directory directory;

  static Future<Journal> open(Directory support, String name) async {
    final directory = await partials(support, name);
    final db = openDatabase('${support.path}/sync.sqlite')
      ..execute('pragma journal_mode = wal')
      ..execute('pragma journal_size_limit = $walBytes')
      ..execute('pragma foreign_keys = on');
    await migrate(db, 'sync', support);
    return Journal._(db, directory);
  }

  /// The folder of the partial downloads of the journal in [support] that
  /// [name] stands for, and gone, those an earlier version kept in [support]:
  /// at start too, so they go whether or not anything downloads.
  static Future<Directory> partials(Directory support, String name) => scratch(Directory('${support.path}/downloads'), name);

  void close() => _db.close();

  File file(String key) => File('${directory.path}/${key.replaceAll('/', '-')}.part');

  /// Starts or resumes [key]'s download of the rendition [identity]; a
  /// different rendition starts over.
  void begin(String key, String identity) {
    final saved = _db.select('select identity from downloads where key = ?', [key]).firstOrNull;
    if (saved?['identity'] == identity) return;
    _db
      ..execute('delete from downloads where key = ?', [key])
      ..execute('insert into downloads (key, identity) values (?, ?)', [key, identity]);
  }

  String? rangeHash(String key, int start) =>
    _db.select('select sha256 from ranges where key = ? and start = ?', [key, start]).firstOrNull?['sha256'] as String?;

  void saveRange(String key, int start, String hash) =>
    _db.execute('insert or replace into ranges (key, start, sha256) values (?, ?, ?)', [key, start, hash]);

  /// Forgets [key]'s download and deletes its file.
  Future<void> forget(String key) async {
    _db.execute('delete from downloads where key = ?', [key]);
    await deleteIfThere(file(key));
  }

  /// Forgets the downloads [keep] lets go of, and those nothing has written
  /// to for [idle], with their files, and deletes the files no download owns,
  /// such as a rewrite that a quit cut short: what nothing would resume stays
  /// no longer. A download owns its rewrite ([rewriteOf]) too: on Android, the
  /// background job's engine may be uploading one beside the app's. Only
  /// while none of this engine's downloads runs.
  Future<void> tidy(bool Function(String key) keep, Duration idle) async {
    // The system empties the caches it's in when it likes (backups.dart's
    // scratch): the downloads start over in it, made again.
    await directory.create(recursive: true);
    final owned = <String>{};
    for (final row in _db.select('select key from downloads')) {
      final key = row['key'] as String;
      final f = file(key);
      final written = await f.exists() ? await f.lastModified() : null;
      if (keep(key) && written != null && DateTime.now().difference(written) < idle) {
        owned.addAll([f.path, rewriteOf(f).path]);
      } else {
        await forget(key);
      }
    }
    await for (final entity in directory.list()) {
      if (entity is File && !owned.contains(entity.path)) await deleteIfThere(entity);
    }
  }

  /// Why [key] was skipped, while that is recent enough to trust.
  String? skipped(String key, Duration within) {
    final row = _db.select('select reason, at from skips where key = ?', [key]).firstOrNull;
    if (row == null) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(row['at'] as int);
    return DateTime.now().difference(at) < within ? row['reason'] as String : null;
  }

  void skip(String key, String reason) => _db.execute(
    'insert or replace into skips (key, reason, at) values (?, ?, ?)',
    [key, reason, DateTime.now().millisecondsSinceEpoch],
  );

  /// The videos added here to [feed], a podcast of the listener's own, still
  /// to be uploaded from this device.
  List<Addition> additions(String feed) => [
    for (final r in _db.select('select * from additions where feed_id is ? order by source_url', [feed]))
      (
        episodeId: r['episode_id'] as String,
        sourceUrl: r['source_url'] as String,
        title: r['title'] as String,
        seconds: r['duration_seconds'] as int?,
      ),
  ];

  void add(String feed, Addition a) => _db.execute(
    '''
      insert or replace into additions (feed_id, episode_id, source_url, title, duration_seconds)
      values (?, ?, ?, ?, ?)
    ''',
    [feed, a.episodeId, a.sourceUrl, a.title, a.seconds],
  );

  void drop(String feed, String episodeId) =>
    _db.execute('delete from additions where feed_id is ? and episode_id is ?', [feed, episodeId]);
}

/// A video the listener added to a podcast of their own, which this device is
/// to upload.
typedef Addition = ({String episodeId, String sourceUrl, String title, int? seconds});

/// Downloads [stream] to [journal]'s file for [key], resuming saved ranges.
/// Throws [MediaUnavailable] when the server refuses it.
Future<File> download(
  HttpClient http,
  Journal journal,
  String key,
  RemoteStream stream,
  Progress progress,
  CancellationToken token,
) async {
  final (total, validator) = await _probe(http, stream, token);
  final revision = validator ?? stream.url.queryParameters['lmt'] ?? '';
  journal.begin(key, '${stream.identity}:$total:$revision');
  final file = journal.file(key);
  // Gone if the system emptied the caches it's in since the pass's tidy, or
  // with no tidy at all: a round asked for mid-pass runs without one.
  await file.parent.create(recursive: true);
  final raf = await file.open(mode: FileMode.append);
  try {
    await raf.truncate(total);
    final starts = [for (var start = 0; start < total; start += rangeBytes) start];
    var received = 0;
    void add(int n) {
      received += n;
      progress(received, total);
    }

    // Writes are serialized: RandomAccessFile allows one operation at a time.
    var writing = Future<void>.value();
    Future<void> write(int start, Uint8List bytes) {
      final done = writing.then((_) async {
        await raf.setPosition(start);
        await raf.writeFrom(bytes);
        await raf.flush();
      });
      writing = done;
      return done;
    }

    Future<Uint8List> read(int start, int length) {
      final done = writing.then((_) async {
        await raf.setPosition(start);
        return raf.read(length);
      });
      writing = done.then((_) {});
      return done;
    }

    var next = 0;
    Future<void> worker() async {
      while (next < starts.length) {
        token.throwIfCancelled();
        final start = starts[next++];
        final end = (start + rangeBytes < total ? start + rangeBytes : total) - 1;
        final length = end - start + 1;
        if (journal.rangeHash(key, start) case final hash?) {
          final saved = await read(start, length);
          if (saved.length == length && sha256.convert(saved).toString() == hash) {
            add(length);
            continue;
          }
        }
        final bytes = await _range(http, stream, start, end, total, validator, (chunk) => add(chunk.length), token);
        await write(start, bytes);
        journal.saveRange(key, start, sha256.convert(bytes).toString());
      }
    }

    await Future.wait([for (var i = 0; i < _rangeWorkers; i++) worker()]);
  } finally {
    await raf.close();
  }
  return file;
}

/// The size of [stream] in bytes, from the player response or else from the media server.
Future<int> mediaLength(HttpClient http, RemoteStream stream, CancellationToken token) async =>
  stream.format.content_length ?? (await _probe(http, stream, token)).$1;

/// The bytes of [stream] from [start] up to [end], in one request: for a
/// small range, such as the segment index.
Future<Uint8List> fetchRange(HttpClient http, RemoteStream stream, int start, int end, int total, CancellationToken token) =>
  _range(http, stream, start, end - 1, total, null, (_) {}, token);

/// The first [end] bytes of [stream] in one request, and the first [first] of
/// them as soon as they're here; a failure of either may go unread.
(Future<Uint8List> first, Future<Uint8List> all) fetchHead(
  HttpClient http,
  RemoteStream stream,
  int first,
  int end,
  int total,
  CancellationToken token,
) {
  final head = Completer<Uint8List>();
  final bytes = BytesBuilder(copy: false);
  final all = _range(http, stream, 0, end - 1, total, null, (chunk) {
    if (head.isCompleted) return;
    bytes.add(chunk);
    if (bytes.length >= first) head.complete(Uint8List.sublistView(bytes.takeBytes(), 0, first));
  }, token);
  all.then<void>((_) {}, onError: (Object e, StackTrace stack) {
    if (!head.isCompleted) head.completeError(e, stack);
  });
  return (head.future, all);
}

/// Less than this, a range the player no longer reads is let finish: that's
/// sooner than a TLS handshake, which its connection saves the next range.
const _finishBytes = 256 << 10;

/// The bytes of [stream] from [start] up to [end], in order, for playing
/// as they arrive. The media servers send a request for more than about
/// 10 MB at a trickle (~32 KB/s), so like [download] this asks for
/// [rangeBytes] at a time: the first alone, so nothing slows the bytes the
/// player waits for, and once it's here four in flight.
Stream<List<int>> streamRange(HttpClient http, RemoteStream stream, int start, int end, int total, CancellationToken token) async* {
  // Ending the stream (the player seeked or stopped) cancels the ranges
  // still in flight.
  final ended = CancellationToken();
  final merged = end - start > _finishBytes ? token.merge(ended) : token;
  final pending = Queue<Stream<List<int>>>();
  var next = start;
  void fill(int most) {
    while (pending.length < most && next < end) {
      final last = (next + rangeBytes < end ? next + rangeBytes : end) - 1;
      // Holds the range's bytes until its turn.
      final range = StreamController<List<int>>();
      unawaited(_range(http, stream, next, last, total, null, range.add, merged).then<void>((_) {}, onError: range.addError).whenComplete(range.close));
      pending.add(range.stream);
      next = last + 1;
    }
  }

  try {
    fill(1);
    while (pending.isNotEmpty) {
      yield* pending.removeFirst();
      fill(_rangeWorkers);
    }
  } finally {
    ended.cancel();
  }
}

/// What YouTube's media servers expect with a request for [stream].
Map<String, String> mediaHeaders(RemoteStream stream) => {
  'Origin': 'https://www.youtube.com',
  'User-Agent': stream.userAgent,
};

/// How far the live stream [stream] goes: its last segment's number and
/// where that segment starts, as its media server says with any answer. Its
/// first segment is the quickest to ask: a range of the stream waits about
/// 8 s for more of it before answering.
Future<({int last, Duration at})> liveHead(HttpClient http, RemoteStream stream, CancellationToken token) async {
  final first = stream.url.replace(queryParameters: {...stream.url.queryParametersAll, 'sq': '0'});
  final response = await net.get(http, first, mediaHeaders(stream), token);
  await net.audible(http, response).drain<void>();
  if (response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
  if (response.statusCode != HttpStatus.ok) {
    throw TransferStatusException('live stream', response.statusCode);
  }
  final last = int.tryParse(response.headers.value('x-head-seqnum') ?? '');
  final at = int.tryParse(response.headers.value('x-head-time-millis') ?? '');
  if (last == null || at == null || last <= 0 || at <= 0) throw StateError('YouTube didn’t say how long the live stream is');
  return (last: last, at: Duration(milliseconds: at));
}

/// The stream's size and validator, from its first byte.
Future<(int, String?)> _probe(HttpClient http, RemoteStream stream, CancellationToken token) async {
  final response = await net.get(http, stream.url, {...mediaHeaders(stream), HttpHeaders.rangeHeader: 'bytes=0-0'}, token);
  await net.audible(http, response).drain<void>();
  if (response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
  if (response.statusCode != HttpStatus.partialContent) throw TransferStatusException('download source', response.statusCode);
  final range = response.headers.value(HttpHeaders.contentRangeHeader) ?? '';
  // A live stream YouTube hasn't processed yet: it has segments, and no
  // length to download (streamed, StreamServer plays the segments).
  if (range == 'bytes 0-0/*') throw const VideoUnavailable(processingReason);
  final total = range.startsWith('bytes 0-0/') ? int.tryParse(range.substring('bytes 0-0/'.length)) : null;
  if (total == null || total <= 0 || total > 5000000000) throw StateError('invalid initial media range "$range"');
  var validator = response.headers.value(HttpHeaders.etagHeader);
  if (validator == null || validator.startsWith('W/')) validator = response.headers.value(HttpHeaders.lastModifiedHeader);
  return (total, validator);
}

/// How fast the network gave what was fetched to play, lately.
final network = NetworkMeter._();

final class NetworkMeter {
  NetworkMeter._();
  final _busy = Stopwatch();
  int _running = 0;
  int _bytes = 0;

  /// Bits a second; null until enough was fetched to tell.
  double? get bitsPerSecond => _bits;
  double? _bits;

  /// Enough to tell: less says more of the wait for it than of the network.
  static const _enoughBytes = 192 << 10;
  static const _enoughTime = Duration(milliseconds: 1500);

  void begin() {
    if (_running++ == 0) _busy.start();
  }

  void received(int bytes) {
    _bytes += bytes;
    if (_bytes >= _enoughBytes || (_bytes > 0 && _busy.elapsed >= _enoughTime)) _count();
  }

  void end() {
    if (--_running == 0) _busy.stop();
  }

  void _count() {
    final us = _busy.elapsedMicroseconds;
    if (us <= 0) return;
    final bits = _bytes * 8 * 1e6 / us;
    final before = _bits;
    _bits = before == null ? bits : before * 0.7 + bits * 0.3;
    _bytes = 0;
    _busy.reset();
  }
}

Future<Uint8List> _range(
  HttpClient http,
  RemoteStream stream,
  int start,
  int end,
  int total,
  String? validator,
  void Function(List<int> chunk) received,
  CancellationToken token,
) async {
  network.begin();
  try {
    return await _fetch(http, stream, start, end, total, validator, (chunk) {
      network.received(chunk.length);
      received(chunk);
    }, token);
  } finally {
    network.end();
  }
}

Future<Uint8List> _fetch(
  HttpClient http,
  RemoteStream stream,
  int start,
  int end,
  int total,
  String? validator,
  void Function(List<int> chunk) received,
  CancellationToken token,
) async {
  final response = await net.get(http, stream.url, {
    ...mediaHeaders(stream),
    HttpHeaders.rangeHeader: 'bytes=$start-$end',
    HttpHeaders.ifRangeHeader: ?validator,
  }, token);
  if (response.statusCode != HttpStatus.partialContent) {
    // A link works from the address that asked for it: an IPv4 link refused
    // over IPv6 says which went where.
    final link = stream.url.queryParameters['ip'] ?? '';
    _log.warning(
      'HTTP ${response.statusCode} for $start-$end from ${stream.url.host} over ${response.connectionInfo?.remoteAddress.type.name}, '
      'with a link for ${link.contains(':') ? 'IPv6' : 'IPv4'}',
    );
    await net.audible(http, response).drain<void>();
    if (response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
    throw TransferStatusException('download source', response.statusCode);
  }
  if (response.headers.value(HttpHeaders.contentRangeHeader) != 'bytes $start-$end/$total') {
    await net.audible(http, response).drain<void>();
    throw StateError('media range differs from the requested bytes');
  }
  final length = end - start + 1;
  final bytes = BytesBuilder(copy: false);
  final done = Completer<void>();
  final subscription = net.audible(http, response).listen(
    (chunk) {
      if (bytes.length + chunk.length > length) {
        done.completeError(StateError('media range exceeded its declared length'));
        return;
      }
      bytes.add(chunk);
      received(chunk);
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
  if (bytes.length != length) throw const HttpException('media range was truncated');
  return bytes.takeBytes();
}
