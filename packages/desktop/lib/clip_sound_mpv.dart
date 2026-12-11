// A stretch of an episode's sound as samples, for a quote's video
// (quote_video.dart): a libmpv of its own reads it from wherever the episode
// plays from (a download, Listenjar's stored copy, YouTube's stream through
// the stream server, a feed's file) and decodes just that stretch into a WAV
// file, never to the speakers. Its pcm output writes as fast as it decodes,
// so a quote takes about as long as fetching it.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:video_frames/video_frames.dart' show PcmAudio;

import 'log.dart';
import 'player_end.dart';
import 'rss.dart' show userAgent;
import 'sound_mpv.dart' show mpvTimeout, mpvUrl;

final _log = Logger('quote video');

/// What the samples are: what the encoders take everywhere.
const clipRate = 48000;
const clipChannels = 2;

/// [from] to [to] of the sound at [url], 16-bit stereo at [clipRate].
Future<PcmAudio> cutSound(Uri url, Duration from, Duration to, CancellationToken token) async {
  mk.MediaKit.ensureInitialized();
  final folder = await Directory.systemTemp.createTemp('listenjar-clip');
  final file = File('${folder.path}/clip.wav');
  final player = mk.Player(
    configuration: const mk.PlayerConfiguration(title: 'Listenjar', bufferSize: 8 << 20, iosManageAudioSession: false),
  );
  final native = player.platform! as mk.NativePlayer;
  PlayerEnd? end;
  final ended = Completer<void>();
  try {
    end = await PlayerEnd.of(native);
    for (final (name, value) in [
      // Into the file, never the speakers. Each file's end closes it, so
      // what's written is all there once it ends: ended, not held open
      // there, as media_kit has it.
      ('ao', 'pcm'),
      ('keep-open', 'no'),
      ('ao-pcm-file', file.path),
      ('ao-pcm-waveheader', 'yes'),
      ('gapless-audio', 'no'),
      ('audio-format', 's16'),
      ('audio-samplerate', '$clipRate'),
      ('audio-channels', 'stereo'),
      ('vid', 'no'),
      ('sid', 'no'),
      // From the first word's first sample.
      ('hr-seek', 'yes'),
      ('volume', '100'),
      ('mute', 'no'),
      ('cache-on-disk', 'no'),
      ('user-agent', userAgent),
      ('network-timeout', mpvTimeout(url)),
    ]) {
      await native.setProperty(name, value);
    }
    await native.observeEvent(mpv.mpv_event_id.MPV_EVENT_END_FILE, (event) async {
      final data = event.ref.data.cast<mpv.mpv_event_end_file>().ref;
      if (ended.isCompleted) return;
      if (data.reason == mpv.mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) {
        final said = native.mpv.mpv_error_string(data.error).cast<Utf8>().toDartString();
        ended.completeError(HttpException('libmpv: $said', uri: url));
      } else if (data.reason == mpv.mpv_end_file_reason.MPV_END_FILE_REASON_EOF) {
        ended.complete();
      }
    });
    await player.open(mk.Media(mpvUrl(url), start: from, end: to), play: true);
    // Fetching it may be slow, but not this slow.
    await ended.future.timeout(const Duration(seconds: 90) + (to - from)).asCancellable(token);
  } finally {
    unawaited(player.stop().then((_) => player.dispose()).whenComplete(() => end?.cancel()).catchError((Object e) {
      _log.fine('the clip’s libmpv', e);
    }));
  }
  try {
    final frames = ((to - from).inMicroseconds * clipRate / Duration.microsecondsPerSecond).round();
    return _wav(await file.readAsBytes(), frames);
  } finally {
    unawaited(folder.delete(recursive: true).then((_) {}, onError: (_) {}));
  }
}

/// The samples of a WAV file libmpv wrote, [frames] of them: what it wrote
/// past the end is cut, and what it didn't reach is silence.
PcmAudio _wav(Uint8List bytes, int frames) {
  final view = ByteData.sublistView(bytes);
  var at = 12;
  var channels = clipChannels;
  var rate = clipRate;
  int? data;
  int? length;
  while (at + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes, at, at + 4);
    final size = view.getUint32(at + 4, Endian.little);
    if (id == 'fmt ' && at + 24 <= bytes.length) {
      channels = view.getUint16(at + 10, Endian.little);
      rate = view.getUint32(at + 12, Endian.little);
    }
    if (id == 'data') {
      data = at + 8;
      // Not filled in if it was never closed: then all there is.
      length = size == 0 || size == 0xFFFFFFFF || data + size > bytes.length ? bytes.length - data : size;
      break;
    }
    at += 8 + size + (size & 1);
  }
  if (data == null || length == null) throw const FormatException('libmpv wrote no sound');
  if (rate != clipRate || channels != clipChannels) throw FormatException('libmpv wrote $rate Hz, $channels channels');
  final samples = Int16List(frames * channels);
  final have = (length ~/ 2).clamp(0, samples.length);
  samples.setAll(0, Int16List.sublistView(Uint8List.fromList(bytes.sublist(data, data + have * 2))));
  return PcmAudio(samples, sampleRate: rate, channels: channels);
}
