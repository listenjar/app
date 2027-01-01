// Downloading a YouTube stream to this computer in ranges that survive a
// restart; uploads.dart sends it on to R2. Ported from the Listenbox client's Go sync
// engine (crates/sync-engine/download.go): 1 MiB ranges, four at a time, each
// range's SHA-256 journaled once it is on disk, so a resumed download fetches
// only what is missing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'db.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'backups.dart' if (dart.library.js_interop) 'backups_web.dart';
import 'backend/api.dart' show ApiStatusException;
import 'chapters.dart' show Chapter;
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
  // Of what stands before Listenjar's server, or before the listener: the
  // server's own failures are 500.
  ApiStatusException(statusCode: HttpStatus.badGateway || HttpStatus.serviceUnavailable || HttpStatus.gatewayTimeout) => true,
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
  /// different rendition starts over, with none of the other's bytes.
  Future<void> begin(String key, String identity) async {
    final saved = _db.select('select identity from downloads where key = ?', [key]).firstOrNull;
    if (saved?['identity'] == identity) return;
    await forget(key);
    _db.execute('insert into downloads (key, identity) values (?, ?)', [key, identity]);
  }

  /// The downloads begun and not yet uploaded, or moved where they play from.
  List<String> get unfinished => [for (final r in _db.select('select key from downloads')) r['key'] as String];

  String? rangeHash(String key, int start) =>
    _db.select('select sha256 from ranges where key = ? and start = ?', [key, start]).firstOrNull?['sha256'] as String?;

  void saveRange(String key, int start, String hash) =>
    _db.execute('insert or replace into ranges (key, start, sha256) values (?, ?, ?)', [key, start, hash]);

  /// The file of [key] is gone or another: none of its ranges are there, nor
  /// what was made of them.
  void lost(String key) {
    _db.execute('delete from ranges where key = ?', [key]);
    unready(key);
  }

  /// Forgets [key]'s download and deletes its files: its own, the rewrite of it,
  /// and the pieces iOS put beside it.
  Future<void> forget(String key) async {
    _db.execute('delete from downloads where key = ?', [key]);
    final path = file(key).path;
    for (final f in await _files()) {
      if (_isOf(path, f)) await deleteIfThere(f);
    }
  }

  /// Whether [f] is the download at [path], or made beside it.
  static bool _isOf(String path, File f) => f.path == path || f.path.startsWith('$path.');

  /// What's there, unless the system emptied the caches it's in.
  Future<List<File>> _files() async {
    try {
      return [await for (final entity in directory.list()) if (entity is File) entity];
    } on PathNotFoundException {
      return const [];
    }
  }

  /// Forgets the downloads [keep] lets go of, and those nothing has written
  /// to for [idle], twice that where the system goes on with them ([hand]), with
  /// their files, and deletes the files no download owns, such as a rewrite that
  /// a quit cut short: what nothing would resume stays no longer. A download
  /// owns its rewrite (faststart.dart) too: on Android, the background job's
  /// engine may be uploading one beside the app's. So it does the pieces iOS puts
  /// beside it (system_transfers.dart). Only while none of this engine's
  /// downloads runs.
  Future<void> tidy(bool Function(String key) keep, Duration idle) async {
    // The system empties the caches it's in when it likes (backups.dart's
    // scratch): the downloads start over in it, made again.
    await directory.create(recursive: true);
    final files = await _files();
    final handed = {for (final h in handOffs) h.key};
    final owned = <String>{};
    for (final key in unfinished) {
      final path = file(key).path;
      DateTime? written;
      for (final f in files) {
        if (!_isOf(path, f)) continue;
        final FileStat(:type, :modified) = await f.stat();
        if (type != FileSystemEntityType.notFound && (written == null || modified.isAfter(written))) written = modified;
      }
      if (keep(key) && written != null && DateTime.now().difference(written) < (handed.contains(key) ? idle * 2 : idle)) {
        owned.add(path);
      } else {
        await forget(key);
      }
    }
    for (final f in files) {
      if (!owned.any((path) => _isOf(path, f))) await deleteIfThere(f);
    }
  }

  /// Notes that the system goes on with [handed], whose download has begun.
  void hand(HandOff handed) => _db.execute(
    '''
      insert or replace into handoffs
        (key, episode_id, title, content_type, url, user_agent, total, validator, chapters)
      values (?, ?, ?, ?, ?, ?, ?, ?, ?)
    ''',
    [
      handed.key,
      handed.episodeId,
      handed.title,
      handed.contentType,
      '${handed.url}',
      handed.userAgent,
      handed.total,
      handed.validator,
      jsonEncode([for (final c in handed.chapters) [c.start.inMilliseconds, c.title]]),
    ],
  );

  /// What the system goes on with: [key], or all of it.
  HandOff? handOff(String key) => _handOffs('where key = ?', [key]).firstOrNull;
  List<HandOff> get handOffs => _handOffs('', const []);

  List<HandOff> _handOffs(String where, List<Object?> values) => [
    for (final r in _db.select('select * from handoffs join downloads using (key) $where', values))
      (
        key: r['key'] as String,
        episodeId: r['episode_id'] as String,
        title: r['title'] as String,
        contentType: r['content_type'] as String,
        url: Uri.parse(r['url'] as String),
        userAgent: r['user_agent'] as String,
        identity: r['identity'] as String,
        total: r['total'] as int,
        validator: r['validator'] as String?,
        chapters: [
          for (final c in jsonDecode(r['chapters'] as String) as List)
            (start: Duration(milliseconds: (c as List)[0] as int), title: c[1] as String),
        ],
        ready: r['ready'] == 1,
        upload: switch (r['upload'] as String?) {
          final said? => jsonDecode(said) as Map<String, Object?>,
          null => null,
        },
      ),
  ];

  /// The skipped videos of [feed] ([skip]) that are to be asked about again once
  /// that is [within] ago, but those [older] tells: they'll be as old then.
  List<String> skips(String feed, Duration within, bool Function(String reason) older) => [
    for (final r in _db.select(
      'select key, reason from skips where key > ? and key < ? and at > ? order by key',
      ['$feed/', '${feed}0', DateTime.now().subtract(within).millisecondsSinceEpoch],
    ))
      if (!older(r['reason'] as String)) r['key'] as String,
  ];

  /// [key]'s file to upload is made; the API said to send it to [upload].
  void ready(String key) => _db.execute('update handoffs set ready = 1 where key = ?', [key]);
  void unready(String key) => _db.execute('update handoffs set ready = 0, upload = null where key = ?', [key]);
  void sendTo(String key, Map<String, Object?> upload) =>
    _db.execute('update handoffs set upload = ? where key = ?', [jsonEncode(upload), key]);

  /// The system doesn't go on with [key]; what's there of it stays.
  void unhand(String key) => _db.execute('delete from handoffs where key = ?', [key]);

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

  /// What [feed]'s show and RSS looked like when the whole show last had
  /// nothing to bring up, and when that was.
  ({String seen, DateTime at})? look(String feed) => switch (_db.select('select seen, at from looks where feed_id = ?', [feed]).firstOrNull) {
    final row? => (seen: row['seen'] as String, at: DateTime.fromMillisecondsSinceEpoch(row['at'] as int)),
    null => null,
  };

  void saveLook(String feed, String seen) => _db.execute(
    'insert or replace into looks (feed_id, seen, at) values (?, ?, ?)',
    [feed, seen, DateTime.now().millisecondsSinceEpoch],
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

/// A video the system brings up, with or without the app: from [url] into the
/// download [key]'s file, [total] bytes of the rendition [identity], rewritten
/// with its [chapters] once it's whole ([ready]), and on to [upload].
typedef HandOff = ({
  String key,
  String episodeId,
  String title,
  String contentType,
  Uri url,
  String userAgent,
  String identity,
  int total,
  String? validator,
  List<Chapter> chapters,
  bool ready,
  Map<String, Object?>? upload,
});

/// A stream's address on YouTube's media servers, and the client it's for.
typedef MediaLink = ({Uri url, String userAgent});

/// A download's file as it fills up, a range at a time in any order, each
/// journaled once it's on disk.
final class Partial {
  Partial._(this._journal, this._key, this.file, this.total, this._raf);
  final Journal _journal;
  final String _key;
  final File file;
  final int total;
  final RandomAccessFile _raf;

  /// Where the ranges that are there start.
  final _there = <int>{};

  /// How many bytes are there.
  int get received => _received;
  int _received = 0;

  /// [key]'s, [total] bytes of the rendition [identity], with the ranges it has
  /// from before.
  static Future<Partial> open(Journal journal, String key, String identity, int total) async {
    await journal.begin(key, identity);
    final file = journal.file(key);
    // Gone if the system emptied the caches it's in since the pass's tidy, or
    // with no tidy at all: a round asked for mid-pass runs without one.
    await file.parent.create(recursive: true);
    if (!await file.exists() || await file.length() != total) journal.lost(key);
    final part = Partial._(journal, key, file, total, await file.open(mode: FileMode.append));
    try {
      await part._raf.truncate(total);
      for (var start = 0; start < total; start += rangeBytes) {
        final hash = journal.rangeHash(key, start);
        if (hash == null) continue;
        if (hash == _whole) {
          part._has(start);
          continue;
        }
        await part._raf.setPosition(start);
        final saved = await part._raf.read(part._length(start));
        if (saved.length == part._length(start) && sha256.convert(saved).toString() == hash) part._has(start);
      }
      return part;
    } catch (_) {
      await part.close();
      rethrow;
    }
  }

  int _length(int start) => min(rangeBytes, total - start);

  void _has(int start) {
    if (_there.add(start)) _received += _length(start);
  }

  /// Where the ranges that aren't there start, of the [bytes] from [from].
  List<int> lacks(int from, int bytes) => [
    for (var start = from; start < min(from + bytes, total); start += rangeBytes)
      if (!_there.contains(start)) start,
  ];

  // One at a time: RandomAccessFile allows one operation at a time.
  var _writing = Future<void>.value();

  /// Puts the range that starts at [start] on disk.
  Future<void> write(int start, Uint8List bytes) {
    if (bytes.length != _length(start)) throw StateError('a range of ${bytes.length} bytes at $start of $total');
    final done = _writing.then((_) async {
      if (_there.contains(start)) return;
      await _raf.setPosition(start);
      await _raf.writeFrom(bytes);
      await _raf.flush();
      _journal.saveRange(_key, start, sha256.convert(bytes).toString());
      _has(start);
    });
    _writing = done.then((_) {}, onError: (_) {});
    return done;
  }

  /// Puts [piece], a file of all the bytes from [start] to the end of its
  /// ranges, on disk. It came whole, so its ranges aren't checked, here or as
  /// it's opened again: iOS gives an app it woke half a minute, slowed down, and
  /// the checksums of a long episode would take most of it.
  Future<void> place(int start, File piece) {
    final done = _writing.then((_) async {
      final from = await piece.open();
      try {
        final buffer = Uint8List(rangeBytes);
        await _raf.setPosition(start);
        while (true) {
          final n = await from.readInto(buffer);
          if (n == 0) break;
          await _raf.writeFrom(buffer, 0, n);
        }
        await _raf.flush();
      } finally {
        await from.close();
      }
      for (var at = start; at < start + await piece.length(); at += rangeBytes) {
        _journal.saveRange(_key, at, _whole);
        _has(at);
      }
    });
    _writing = done.then((_) {}, onError: (_) {});
    return done;
  }

  Future<void> close() async {
    await _writing;
    await _raf.close();
  }
}

/// In place of its checksum, for a range of a [Partial.place]d piece.
const _whole = '';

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
  final link = linkOf(stream);
  final (total, validator) = await probe(http, link, token);
  final part = await Partial.open(journal, key, identityOf(stream, total, validator), total);
  try {
    final lacks = part.lacks(0, total);
    var received = part.received;
    var next = 0;
    progress(received, total);
    await fill(http, link, part, () => next < lacks.length ? lacks[next++] : null, validator, (n) {
      received += n;
      progress(received, total);
    }, token);
  } finally {
    await part.close();
  }
  return part.file;
}

/// Which bytes [stream] is, [total] of them: a saved download goes on only with
/// the same.
String identityOf(RemoteStream stream, int total, String? validator) =>
  '${stream.identity}:$total:${validator ?? stream.url.queryParameters['lmt'] ?? ''}';

/// Fetches the ranges of [part] that [next] says to, until it says no more, a
/// few at a time, telling [received] of the bytes as they come.
Future<void> fill(
  HttpClient http,
  MediaLink link,
  Partial part,
  int? Function() next,
  String? validator,
  void Function(int bytes) received,
  CancellationToken token,
) async {
  Future<void> worker() async {
    while (true) {
      token.throwIfCancelled();
      final start = next();
      if (start == null) return;
      final end = min(start + rangeBytes, part.total) - 1;
      await part.write(start, await _range(http, link, start, end, part.total, validator, (chunk) => received(chunk.length), token));
    }
  }

  await Future.wait([for (var i = 0; i < _rangeWorkers; i++) worker()]);
}

/// The size of [stream] in bytes, from the player response or else from the media server.
Future<int> mediaLength(HttpClient http, RemoteStream stream, CancellationToken token) async =>
  stream.format.content_length ?? (await probe(http, linkOf(stream), token)).$1;

/// The bytes of [stream] from [start] up to [end], in one request, and to
/// [received] as they arrive. The media servers send a request for more than
/// about 10 MB at a trickle (~32 KB/s): playing asks for [rangeBytes] at most
/// at a time, like [download].
Future<Uint8List> fetchRange(
  HttpClient http,
  RemoteStream stream,
  int start,
  int end,
  int total,
  CancellationToken token, {
  void Function(List<int> chunk)? received,
}) => _range(http, linkOf(stream), start, end - 1, total, null, received ?? (_) {}, token);

/// What YouTube's media servers expect with a request for [stream].
Map<String, String> mediaHeaders(RemoteStream stream) => _headers(linkOf(stream));
Map<String, String> _headers(MediaLink link) => {
  'Origin': 'https://www.youtube.com',
  'User-Agent': link.userAgent,
};

MediaLink linkOf(RemoteStream stream) => (url: stream.url, userAgent: stream.userAgent);

/// The same with a request for the bytes from [start] to [end], unless
/// [validator] says they're others by now.
Map<String, String> rangeHeaders(MediaLink link, int start, int end, String? validator) => {
  ..._headers(link),
  HttpHeaders.rangeHeader: 'bytes=$start-$end',
  HttpHeaders.ifRangeHeader: ?validator,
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

/// Throws [MediaUnavailable] when the server refuses the last of the [total]
/// bytes at [link]. Of an address it doesn't trust it gives the first megabyte
/// all the same, so [probe] hears nothing of it.
Future<void> probeEnd(HttpClient http, MediaLink link, int total, CancellationToken token) async {
  final response = await net.get(http, link.url, rangeHeaders(link, total - 1, total - 1, null), token);
  await net.audible(http, response).drain<void>();
  if (response.statusCode == HttpStatus.forbidden) throw const MediaUnavailable();
  if (response.statusCode != HttpStatus.partialContent) throw TransferStatusException('download source', response.statusCode);
}

/// The size and validator of what's at [link], from its first byte. Throws
/// [MediaUnavailable] when the server refuses it.
Future<(int, String?)> probe(HttpClient http, MediaLink link, CancellationToken token) async {
  final response = await net.get(http, link.url, rangeHeaders(link, 0, 0, null), token);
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

  /// How long [bytes] take, in seconds.
  double takes(int bytes) => switch (_bits) {
    final bits? => bytes * 8 / bits,
    null => double.infinity,
  };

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
  MediaLink link,
  int start,
  int end,
  int total,
  String? validator,
  void Function(List<int> chunk) received,
  CancellationToken token,
) async {
  final response = await net.get(http, link.url, rangeHeaders(link, start, end, validator), token, keeps: true);
  if (response.statusCode != HttpStatus.partialContent) {
    // A link works from the address that asked for it: an IPv4 link refused
    // over IPv6 says which went where.
    final ip = link.url.queryParameters['ip'] ?? '';
    _log.warning(
      'HTTP ${response.statusCode} for $start-$end from ${link.url.host} over ${response.connectionInfo?.remoteAddress.type.name}, '
      'with a link for ${ip.contains(':') ? 'IPv6' : 'IPv4'}',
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
      network.received(chunk.length);
      received(chunk);
    },
    onError: done.completeError,
    onDone: () => done.isCompleted ? null : done.complete(),
    cancelOnError: true,
  );
  // From here: opening a connection says nothing of how fast it brings.
  network.begin();
  try {
    await done.future.asCancellable(token);
  } finally {
    network.end();
    await subscription.cancel();
  }
  if (bytes.length != length) throw const HttpException('media range was truncated');
  return bytes.takeBytes();
}
