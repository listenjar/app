// Transfers the system makes for the app, which go on while it's suspended or
// isn't running: iOS's background URLSession (ios/Runner/Transfers.swift).
// sync.dart gives it the audio on its way to an RSS feed. The other platforms
// let the app run, and it does its own.
//
// What iOS is asked for while the app is in front starts at once and goes on
// when the listener leaves. What it's asked for while the app is in the
// background starts when iOS sees fit, on Wi-Fi and a charger if it can. So
// whatever moves nothing for a while ([systemStill]) the app moves itself, for
// as long as it runs: the first to finish counts, and the other is dropped. So
// it does what the media servers refuse the system: they give a video only to
// the address that asked YouTube for it, and the system may go by another
// (ipv6_first.dart).
//
// iOS keeps what it was asked for across the app's launches, and nothing of
// what came of it while the app wasn't there to hear: a download that's done is
// a file in its place, and the rest is asked for again.
import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException;
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding;

import 'backend/api.dart' show PresignedUpload;
import 'log.dart';
import 'os.dart';
import 'transfer.dart';
import 'uploads.dart';
import 'youtube.dart' show MediaUnavailable;

final _log = Logger('system transfers');

/// The system's, where it makes any.
SystemTransfers? systemTransfers = Platform.isIOS ? SystemTransfers() : null;

/// How long the system may move nothing before the app does it itself.
Duration systemStill = const Duration(seconds: 4);

/// The biggest file the app sends itself while it isn't in front. The half a
/// minute it has then may not do for more, and the system would send all of it
/// again.
const _uploadBehind = 20 * 1000 * 1000;

bool _inFront() => switch (WidgetsBinding.instance.lifecycleState) {
  AppLifecycleState.resumed || AppLifecycleState.inactive => true,
  AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached || null => false,
};

/// One request's worth of a download: the media servers send a request for more
/// than about 10 MB at a trickle ([fetchRange]).
const pieceBytes = 9 * rangeBytes;

/// The system is done with [id], one way or another: the server answered with
/// [status], or it never did, by [error].
typedef SystemEnded = ({String id, int? status, String? error});

final class SystemTransfers {
  static const _channel = MethodChannel('listenjar/transfers');

  final _ended = StreamController<SystemEnded>.broadcast(sync: true);
  final _moved = StreamController<Map<String, int>>.broadcast(sync: true);

  /// What ended since the app listens, and how many bytes of each are through,
  /// a few times a second.
  Stream<SystemEnded> get ended => _ended.stream;
  Stream<Map<String, int>> get moved => _moved.stream;

  bool _listens = false;
  void _listen() {
    if (_listens) return;
    _listens = true;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'moved':
          _moved.add((call.arguments as Map).cast<String, int>());
        case 'ended':
          final said = (call.arguments as Map).cast<String, Object?>();
          _ended.add((id: said['id'] as String, status: said['status'] as int?, error: said['error'] as String?));
        default:
          throw MissingPluginException();
      }
    });
  }

  /// What the system still has to do, with how many bytes of each are through.
  Future<Map<String, int>> running() async {
    _listen();
    return await _channel.invokeMapMethod<String, int>('running') ?? const {};
  }

  /// Has the system fetch [url] into [to], whole or not at all: [bytes] of it.
  static Map<String, Object?> download(String id, Uri url, Map<String, String> headers, File to, int bytes) =>
    {'id': id, 'method': 'GET', 'url': '$url', 'headers': headers, 'to': to.path, 'bytes': bytes};

  /// Has the system send [from], which stays until it's done, to [put].
  static Map<String, Object?> upload(String id, PresignedUpload put, File from, int bytes) => {
    'id': id,
    'method': put.method.value,
    'url': put.url,
    'headers': {for (final MapEntry(:key, :value) in put.headers.entries) key: '$value'},
    'from': from.path,
    'bytes': bytes,
  };

  Future<void> begin(List<Map<String, Object?>> transfers) async {
    _listen();
    if (transfers.isNotEmpty) await _channel.invokeMethod<void>('begin', transfers);
  }

  /// Has the system drop [ids]. It says nothing of them any more.
  Future<void> cancel(Iterable<String> ids) async {
    if (ids.isNotEmpty) await _channel.invokeMethod<void>('cancel', [...ids]);
  }

  /// Drops all of the hand-offs [gone] says are over.
  Future<void> drop(bool Function(String key) gone) async =>
    cancel([for (final id in (await running()).keys) if (gone(handOffOf(id))) id]);
}

/// A piece of the hand-off [key]'s download, by where it starts, and its upload.
String _pieceOf(String key, int start) => '$key#$start';
String _uploadOf(String key) => '$key#upload';

/// The hand-off a transfer is of.
String handOffOf(String id) => id.substring(0, id.lastIndexOf('#'));

/// Downloads what [handed] lacks, by the system, into its file. Cancelled, the
/// system goes on, and the next call takes what it did meanwhile. Throws
/// [MediaUnavailable] once the server refuses its address, as it does after a
/// few hours or from another network.
Future<File> downloadBySystem(
  SystemTransfers system,
  HttpClient http,
  Journal journal,
  HandOff handed,
  Progress progress,
  CancellationToken token, {
  required bool resumed,
}) async {
  final link = (url: handed.url, userAgent: handed.userAgent);
  final part = await Partial.open(journal, handed.key, handed.identity, handed.total);
  final done = CancellableCompleter<void>(token);
  // It may be over before it's waited for.
  done.future.ignore();
  void fail(Object error, StackTrace stack) {
    if (!done.isCompleted) done.completeError(error, stack);
  }

  // Ends what the app does itself.
  final over = CancellationToken();
  final moved = <String, int>{};
  final still = Stopwatch()..start();
  // The server refused the system: the rest is the app's, unless it's refused too.
  var refused = false;
  bool helps() => !done.isCompleted && (refused || still.elapsed >= systemStill);
  void say() => progress(min(part.received + moved.values.fold(0, (a, b) => a + b), part.total), part.total);

  final lacking = <String, int>{
    for (var start = 0; start < part.total; start += pieceBytes)
      if (part.lacks(start, pieceBytes).isNotEmpty) _pieceOf(handed.key, start): start,
  };
  File pieceAt(int start) => File('${part.file.path}.$start');
  int bytesAt(int start) => min(pieceBytes, part.total - start);

  Future<bool> takeNow(String id, int start) async {
    final piece = pieceAt(start);
    if (!await piece.exists()) return !lacking.containsKey(id);
    final whole = await piece.length() == bytesAt(start);
    if (whole) {
      await part.place(start, piece);
      lacking.remove(id);
    }
    moved.remove(id);
    await deleteIfThere(piece);
    return whole;
  }

  // One at a time: what ended before the app listened may be told of as it looks.
  var taking = Future<void>.value();

  /// Takes the piece at [start] in, if the system left it whole.
  Future<bool> take(String id, int start) {
    final taken = taking.then((_) => takeNow(id, start));
    taking = taken.then((_) {}, onError: (_) {});
    return taken;
  }

  final subscriptions = [
    system.moved.listen((bytes) {
      for (final MapEntry(key: id, value: n) in bytes.entries) {
        if (!lacking.containsKey(id) || moved[id] == n) continue;
        moved[id] = n;
        still.reset();
      }
      say();
    }),
    system.ended.listen((ended) async {
      final start = lacking[ended.id];
      if (start == null || done.isCompleted) return;
      still.reset();
      try {
        if (ended.status == HttpStatus.partialContent && await take(ended.id, start)) {
          say();
          if (lacking.isEmpty && !done.isCompleted) done.complete();
          return;
        }
        if (ended.status == HttpStatus.forbidden) {
          moved.remove(ended.id);
          if (!refused) _log.info('YouTube refuses iOS a download: the app tries it');
          refused = true;
          return;
        }
        throw switch (ended) {
          // Cut short, or its file didn't get to its place.
          (status: HttpStatus.partialContent, error: _, id: _) => const HttpException('iOS left no whole piece of a download'),
          (:final status?, error: _, id: _) => TransferStatusException('download source', status),
          (:final error, status: _, id: _) => HttpException('iOS gave up on a download: $error'),
        };
      } catch (error, stack) {
        fail(error, stack);
      }
    }),
  ];

  var helping = false;

  /// From the end: the system goes from the start.
  Future<void> help() async {
    helping = true;
    try {
      while (lacking.isNotEmpty && helps()) {
        final MapEntry(key: id, value: start) = lacking.entries.last;
        final ranges = part.lacks(start, pieceBytes);
        await fill(http, link, part, () => ranges.isEmpty ? null : ranges.removeAt(0), handed.validator, (_) {}, token.merge(over));
        if (lacking.remove(id) != null) {
          moved.remove(id);
          await system.cancel([id]);
          await deleteIfThere(pieceAt(start));
        }
        say();
        if (lacking.isEmpty && !done.isCompleted) done.complete();
      }
    } on CancelledException {
      // The system was first, or the app is about to be suspended.
    } catch (error, stack) {
      fail(error, stack);
    } finally {
      helping = false;
    }
  }

  Timer? helper;
  try {
    // What the system finished while nobody was there.
    for (final MapEntry(key: id, value: start) in [...lacking.entries]) {
      await take(id, start);
    }
    if (lacking.isEmpty) return part.file;
    moved.addAll({for (final MapEntry(key: id, value: n) in (await system.running()).entries) if (lacking.containsKey(id)) id: n});
    say();
    final asks = {for (final MapEntry(key: id, value: start) in lacking.entries) if (!moved.containsKey(id)) id: start};
    if (asks.isNotEmpty) {
      // The system would take its time to say so.
      if (resumed) await probeEnd(http, link, part.total, token);
      token.throwIfCancelled();
      await system.begin([
        for (final MapEntry(key: id, value: start) in asks.entries)
          SystemTransfers.download(
            id,
            link.url,
            rangeHeaders(link, start, start + bytesAt(start) - 1, handed.validator),
            pieceAt(start),
            bytesAt(start),
          ),
      ]);
    }
    still.reset();
    helper = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!helping && helps()) unawaited(help());
    });
    await done.future;
    return part.file;
  } finally {
    helper?.cancel();
    over.cancel();
    for (final s in subscriptions) {
      unawaited(s.cancel());
    }
    await part.close();
  }
}

/// Uploads [file] of the hand-off [key], by the system: [presign] and
/// [complete] as [uploadThrough] has them, [put] where it was told to send it
/// already, and [asked] keeps where it's told to now. Cancelled, the system goes
/// on. Whoever's upload lands, even while the app wasn't there, [complete]
/// confirms it, answering null while none has.
Future<void> uploadBySystem(
  SystemTransfers system,
  HttpClient http,
  String key,
  UploadFile file, {
  required PresignedUpload? put,
  required Future<PresignedUpload?> Function() presign,
  required void Function(PresignedUpload put) asked,
  required Future<bool> Function() complete,
  required Progress progress,
  required CancellationToken token,
}) async {
  final id = _uploadOf(key);
  final done = CancellableCompleter<void>(token);
  // It may be over before it's waited for.
  done.future.ignore();
  final still = Stopwatch()..start();
  var sent = 0;
  var patience = systemStill;

  /// Ends the app's own upload, while there is one.
  CancellationToken? helping;
  void fail(Object error, StackTrace stack) {
    if (!done.isCompleted) done.completeError(error, stack);
  }

  final subscriptions = [
    system.moved.listen((bytes) {
      final n = bytes[id];
      if (n == null || n == sent) return;
      sent = n;
      still.reset();
      progress(n, file.byteLength);
      // It goes on after all: two would send the whole of it twice.
      if (helping == null) return;
      helping?.cancel();
      helping = null;
      patience *= 2;
    }),
    system.ended.listen((ended) {
      if (ended.id != id || done.isCompleted) return;
      switch (ended) {
        // Another upload of it landed first and stays: confirming publishes it.
        case (:final status?, error: _, id: _) when status == HttpStatus.preconditionFailed || status ~/ 100 == 2:
          done.complete();
        case (:final status?, error: _, id: _):
          fail(TransferStatusException('upload', status), StackTrace.current);
        case (:final error, status: _, id: _):
          fail(HttpException('iOS gave up on an upload: $error'), StackTrace.current);
      }
    }),
  ];

  Timer? helper;
  Future<void> help(PresignedUpload to) async {
    final own = helping = CancellationToken();
    try {
      await putFileTo(http, file, to, progress, token.merge(own));
      if (done.isCompleted) return;
      await system.cancel([id]);
      if (!done.isCompleted) done.complete();
    } on CancelledException {
      // The system was first, or the app is about to be suspended.
    } catch (error, stack) {
      fail(error, stack);
    }
  }

  try {
    var to = put;
    final through = to == null ? null : (await system.running())[id];
    sent = through ?? 0;
    if (to == null || through == null) {
      // It ended while nobody was there: landed, or not.
      if (to != null && await complete().asCancellable(token)) return;
      to = await presign().asCancellable(token);
      if (to == null) return;
      asked(to);
      token.throwIfCancelled();
      await system.begin([SystemTransfers.upload(id, to, file.file!, file.byteLength)]);
    }
    still.reset();
    final address = to;
    helper = Timer.periodic(const Duration(milliseconds: 500), (_) {
      // With all of it sent, only the answer is to come.
      final waits = sent < file.byteLength ? patience : patience * 8;
      final fits = file.byteLength <= _uploadBehind || _inFront();
      if (helping == null && !done.isCompleted && fits && still.elapsed >= waits) {
        _log.info('iOS hasn’t started an upload: sending it from the app');
        unawaited(help(address));
      }
    });
    await done.future;
    if (!await complete().asCancellable(token)) throw const HttpException('The upload didn’t land');
  } finally {
    helper?.cancel();
    helping?.cancel();
    for (final s in subscriptions) {
      unawaited(s.cancel());
    }
  }
}
