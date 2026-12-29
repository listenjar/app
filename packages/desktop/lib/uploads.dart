// Uploads: the one way the app stores a file with Listenjar, whatever the
// file and whichever R2 bucket keeps it (public.yaml, "Uploads"). It asks
// the API for an upload with the file's type and exact size (NewUpload),
// gets a presigned PUT and the headers to send with it (PresignedUpload),
// sends the bytes straight to the bucket, and confirms, which is when the
// API makes the file live. An episode's audio (sync.dart) and a podcast's
// artwork (feeds.dart) both come through here.
//
// Never a video: a YouTube video's picture stays on this device, so a file
// with a picture in it isn't uploaded, whatever says it's audio.
//
// The PUT only creates (`If-None-Match: *`, among the headers the API signs):
// when another device's upload of the same audio landed first, the bucket
// answers 412 and keeps that one, and confirming publishes it.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'backend/api.dart';
import 'net.dart' as net;
import 'transfer.dart';
import 'upload_put.dart' if (dart.library.js_interop) 'upload_put_web.dart';

/// A file to upload: its type, its exact size, and its bytes, read afresh
/// each time an upload starts.
final class UploadFile {
  UploadFile._audio(File this.file, this.contentType, this.byteLength) : _open = file.openRead;

  UploadFile.image(Uint8List bytes, this.contentType)
    : byteLength = bytes.length,
      file = null,
      _open = (() => Stream.value(bytes));

  /// [file], an episode's audio. Throws [NotAudio] unless sound is all it
  /// has.
  static Future<UploadFile> audio(File file, String contentType) async {
    if (!await _onlySound(file)) throw const NotAudio();
    return UploadFile._audio(file, contentType, await file.length());
  }

  final String contentType;
  final int byteLength;
  final Stream<List<int>> Function() _open;

  /// Where its bytes are, but an image's, which are in memory.
  final File? file;

  NewUpload get request => NewUpload(contentType: NewUploadContentType.fromJson(contentType), byteLength: byteLength);
}

/// A file that was to be uploaded as audio has a picture, or isn't a kind of
/// file this can tell from one that does.
final class NotAudio implements Exception {
  const NotAudio();

  @override
  String toString() => 'Only audio is uploaded, and this isn’t audio';
}

/// Whether [file], as YouTube makes audio (an MP4 or a WebM), has sound and
/// no picture.
Future<bool> _onlySound(File file) async {
  final input = await file.open();
  try {
    final start = await input.read(16);
    if (start.length < 16) return false;
    if (ByteData.sublistView(start).getUint32(0) == 0x1A45DFA3) {
      // A WebM's tracks come before its media.
      await input.setPosition(0);
      final types = _trackTypes(await input.read(256 << 10)).toList();
      return types.isNotEmpty && types.every((type) => type == _audioTrack);
    }
    if (String.fromCharCodes(start, 4, 8) != 'ftyp') return false;
    final tracks = await _handlers(input);
    // A chapter's titles are a text track.
    return tracks.contains('soun') && tracks.every(const {'soun', 'text', 'sbtl'}.contains);
  } finally {
    await input.close();
  }
}

/// A WebM track's TrackType, when it's sound.
const _audioTrack = 2;

/// Every track's type in a WebM's [start] (RFC 9559: Segment, Tracks,
/// TrackEntry, TrackType).
Iterable<int> _trackTypes(Uint8List start, [int at = 0, int? to]) sync* {
  final end = to ?? start.length;
  while (at < end) {
    final (id, idAt) = _vint(start, at, marked: true);
    final (size, dataAt) = _vint(start, idAt, marked: false);
    if (id == null || size == null) return;
    // An unknown size goes on to the end, as one past what was read does.
    final next = size == -1 || dataAt + size > end ? end : dataAt + size;
    switch (id) {
      case 0x18538067 || 0x1654AE6B || 0xAE:
        yield* _trackTypes(start, dataAt, next);
      case 0x83 when next > dataAt:
        yield start[next - 1];
    }
    at = next;
  }
}

/// The EBML number at [at] and where it ends, with its length's marker when
/// [marked] (an ID); -1 for a size that's unknown, null past the end.
(int?, int) _vint(Uint8List bytes, int at, {required bool marked}) {
  if (at >= bytes.length || bytes[at] == 0) return (null, at);
  final length = 9 - bytes[at].bitLength;
  if (at + length > bytes.length) return (null, at);
  var value = marked ? bytes[at] : bytes[at] & ((1 << (8 - length)) - 1);
  var ones = !marked && value == (1 << (8 - length)) - 1;
  for (var i = 1; i < length; i++) {
    value = value << 8 | bytes[at + i];
    ones &= bytes[at + i] == 0xFF;
  }
  return (ones ? -1 : value, at + length);
}

/// What each track of an MP4 holds (ISO/IEC 14496-12, hdlr).
Future<List<String>> _handlers(RandomAccessFile mp4) async {
  final length = await mp4.length();
  var at = 0;
  while (at + 16 <= length) {
    await mp4.setPosition(at);
    final header = await mp4.read(16);
    final data = ByteData.sublistView(header);
    final size = switch (data.getUint32(0)) {
      0 => length - at,
      1 => data.getUint64(8),
      final size => size,
    };
    if (size < 8) break;
    if (String.fromCharCodes(header, 4, 8) == 'moov') {
      await mp4.setPosition(at);
      return _handlersIn(await mp4.read(size)).toList();
    }
    at += size;
  }
  return const [];
}

Iterable<String> _handlersIn(Uint8List moov) sync* {
  final data = ByteData.sublistView(moov);
  Iterable<String> walk(int at, int end) sync* {
    while (at + 8 <= end) {
      final size = data.getUint32(at);
      if (size < 8 || at + size > end) return;
      switch (String.fromCharCodes(moov, at + 4, at + 8)) {
        case 'trak' || 'mdia':
          yield* walk(at + 8, at + size);
        case 'hdlr' when size >= 20:
          yield String.fromCharCodes(moov, at + 16, at + 20);
      }
      at += size;
    }
  }

  yield* walk(8, moov.length);
}

/// Uploads [file]: [presign] asks the API where to (its createUpload or
/// createImageUpload), the bytes go there, and [complete] confirms them (its
/// completeEpisode or completeImage) and is what this returns. [presign]
/// answers null when there is nothing to upload any more (someone else
/// uploaded it first), and then this does too. When the bucket has the file
/// already (412: another device's landed first), [complete] confirms that one.
Future<T?> uploadThrough<T>(
  HttpClient http,
  UploadFile file, {
  required Future<PresignedUpload?> Function(NewUpload) presign,
  required Future<T> Function() complete,
  required CancellationToken token,
  Progress? progress,
}) async {
  final put = await presign(file.request).asCancellable(token);
  if (put == null) return null;
  await putFileTo(http, file, put, progress ?? (_, _) {}, token);
  return complete().asCancellable(token);
}

/// Sends [file] to the presigned [put], with its headers exactly.
Future<void> putFileTo(HttpClient http, UploadFile file, PresignedUpload put, Progress progress, CancellationToken token) async {
  // A browser sends a file of its own itself (upload_put_web.dart): through
  // its HttpClient the whole of it would be in memory first.
  if (file.file case final own? when kIsWeb) {
    final headers = {for (final MapEntry(:key, :value) in put.headers.entries) key: '$value'};
    final (status, said) = await putFile(own, put.method.value, Uri.parse(put.url), headers, progress, token);
    // As below: another upload of it landed first and stays.
    if (status == HttpStatus.preconditionFailed || status ~/ 100 == 2) return;
    throw TransferStatusException('upload ($said)', status);
  }
  final request = await http.openUrl(put.method.value, Uri.parse(put.url)).asCancellable(token);
  final done = CancellableCompleter<void>(token, onCancel: () => request.abort(token.exception));
  // A connection that died while the app slept takes no more and says nothing:
  // waited for, it would hold up every sync after it. A slow one takes a while
  // to send what the system took of the end, so it has longer than a download.
  Timer? silent;
  void heard() {
    silent?.cancel();
    if (done.isCompleted) return;
    silent = Timer(net.silence * 12, () {
      final error = TimeoutException('The upload went silent', net.silence * 12);
      if (!done.isCompleted) done.completeError(error);
      request.done.ignore();
      request.abort(error);
    });
  }

  heard();
  unawaited(() async {
    try {
      put.headers.forEach((name, value) => request.headers.set(name, '$value'));
      request.contentLength = file.byteLength;
      var sent = 0;
      await request.addStream(file._open().map((chunk) {
        heard();
        sent += chunk.length;
        progress(sent, file.byteLength);
        return chunk;
      }));
      final response = await request.close();
      final body = await response.fold<List<int>>([], (all, chunk) {
        if (all.length < 4096) all.addAll(chunk.take(4096 - all.length));
        return all;
      });
      // Another upload of it landed first and stays: confirming publishes it.
      if (response.statusCode == HttpStatus.preconditionFailed) {
        done.complete();
        return;
      }
      if (response.statusCode ~/ 100 != 2) {
        throw TransferStatusException('upload (${String.fromCharCodes(body)})', response.statusCode);
      }
      done.complete();
    } catch (error, stack) {
      if (!done.isCompleted) done.completeError(error, stack);
    }
  }());
  try {
    await done.future;
  } finally {
    silent?.cancel();
  }
}
