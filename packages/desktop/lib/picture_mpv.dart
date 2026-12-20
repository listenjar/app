// The picture through a libmpv (media_kit) of its own, without sound.
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import 'log.dart';
import 'picture.dart';
import 'player_end.dart';
import 'rss.dart' show userAgent;
import 'sound.dart' show SoundException;
import 'sound_mpv.dart';
import 'youtube.dart' show PictureCodec;

final _log = Logger('picture');

final class _Changes extends ChangeNotifier {
  void changed() => notifyListeners();
}

final class MpvPicture implements Picture {
  MpvPicture() {
    _started = _start();
  }

  final _player = mk.Player(
    configuration: const mk.PlayerConfiguration(title: 'Listenjar', bufferSize: 48 << 20, iosManageAudioSession: false),
  );
  late final _controller = mkv.VideoController(_player);
  late final Future<void> _started;
  mk.NativePlayer get _native => _player.platform! as mk.NativePlayer;
  PlayerEnd? _end;

  final _changes = _Changes();
  final _clock = MpvClock();
  bool _disposed = false;
  bool _running = false;
  double _speed = 1;
  Completer<void>? _loading;

  @override
  Listenable get changes => _changes;
  @override
  bool ready = false;
  @override
  bool loaded = false;
  @override
  bool seeking = false;
  @override
  bool ended = false;
  @override
  Size? size;
  @override
  bool? hardware;
  @override
  Duration ahead = Duration.zero;
  @override
  int dropped = 0;
  @override
  int get frames => 0;
  @override
  Object? get failure => null;
  @override
  Map<String, Object?>? get diagnostics => null;
  @override
  double? get fetching => _idle ? null : _speedSeen;
  bool _idle = true;
  double? _speedSeen;

  @override
  Duration get position => _clock.at(running: _running && loaded && !seeking && !ended, speed: _speed);

  void _changed() {
    if (!_disposed) _changes.changed();
  }

  Future<void> _start() async {
    _controller.platform.future.ignore();
    WidgetsBinding.instance.scheduleFrame();
    _end = await PlayerEnd.of(_native);
    for (final (name, value) in const [
      // The sound has a player of its own.
      ('aid', 'no'),
      ('ao', 'null'),
      ('sid', 'no'),
      // Late frames are dropped, rather than the whole held up.
      ('cache-pause', 'no'),
      ('cache-secs', '40'),
      ('cache-on-disk', 'no'),
      ('demuxer-max-back-bytes', '8388608'),
      // Drop non-reference frames while seeking to an exact timestamp:
      // media_kit overrides mpv's default to 'no', making GOP seeks sluggish.
      ('hr-seek-framedrop', 'yes'),
      ('user-agent', userAgent),
    ]) {
      await _native.setProperty(name, value);
    }
    await observeMpvProperties(_native, const {
      'seeking': mpv.mpv_format.MPV_FORMAT_FLAG,
      'hwdec-current': mpv.mpv_format.MPV_FORMAT_STRING,
      'demuxer-cache-duration': mpv.mpv_format.MPV_FORMAT_DOUBLE,
      'demuxer-cache-idle': mpv.mpv_format.MPV_FORMAT_FLAG,
      'cache-speed': mpv.mpv_format.MPV_FORMAT_INT64,
      'frame-drop-count': mpv.mpv_format.MPV_FORMAT_INT64,
    }, (name, format, data) {
      if (_disposed) return;
      switch (name) {
        case 'time-pos':
          final at = mpvDurationData(format, data);
          if (at != null && _loading == null) _clock.set(at);
        case 'seeking':
          final now = mpvFlagData(format, data);
          if (now != seeking) {
            seeking = now;
            _changed();
          }
        case 'eof-reached':
          final now = mpvFlagData(format, data);
          if (now != ended) {
            ended = now;
            _changed();
          }
        case 'hwdec-current':
          final now = switch (mpvStringData(format, data)) {
            '' => null,
            'no' => false,
            _ => true,
          };
          if (now != hardware) {
            hardware = now;
            _changed();
          }
        case 'demuxer-cache-duration':
          ahead = mpvDurationData(format, data) ?? Duration.zero;
        case 'demuxer-cache-idle':
          _idle = mpvFlagData(format, data);
        case 'cache-speed':
          _speedSeen = mpvIntData(format, data)?.toDouble();
        case 'frame-drop-count':
          dropped = mpvIntData(format, data) ?? 0;
      }
    });
    _player.stream.width.listen((_) => _sized());
    _player.stream.height.listen((_) => _sized());
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_FILE_LOADED, (_) async {
      final loading = _loading;
      _loading = null;
      if (_disposed) return;
      loaded = true;
      _changed();
      if (loading != null && !loading.isCompleted) loading.complete();
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_END_FILE, (event) async {
      final end = event.ref.data.cast<mpv.mpv_event_end_file>().ref;
      if (end.reason != mpv.mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) return;
      final loading = _loading;
      _loading = null;
      final failure = SoundException('libmpv ${end.error}', transient: end.error == mpv.mpv_error.MPV_ERROR_LOADING_FAILED);
      if (loading != null && !loading.isCompleted) loading.completeError(failure);
    });
  }

  void _sized() {
    final (w, h) = (_player.state.width, _player.state.height);
    if (w == null || h == null || w == 0 || h == 0) return;
    size = Size(w.toDouble(), h.toDouble());
    _changed();
  }

  @override
  Future<void> load(Uri url, {required Duration from}) async {
    await _started;
    if (_disposed) return;
    final loading = _loading = Completer();
    loaded = ready = ended = false;
    _clock.set(from);
    await _native.setProperty('network-timeout', mpvTimeout(url));
    await _player.open(mk.Media(mpvUrl(url), start: from), play: false);
    await loading.future;
    unawaited(_firstFrame());
  }

  Future<void> _firstFrame() async {
    try {
      await _controller.waitUntilFirstFrameRendered;
    } catch (e, stack) {
      _log.warning('No picture', e, stack);
      return;
    }
    if (_disposed) return;
    ready = true;
    _changed();
  }

  Future<void> _set(String name, String value) async {
    if (!_disposed) await _native.command(['set', name, value]);
  }

  @override
  Future<void> play() {
    _clock.set(position);
    _running = true;
    return _set('pause', 'no');
  }

  @override
  Future<void> pause() {
    final at = position;
    _running = false;
    _clock.set(at);
    return _set('pause', 'yes');
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || !loaded) return;
    seeking = true;
    _clock.set(position);
    await _native.command(['seek', mpvSeconds(position), 'absolute+exact']);
  }

  @override
  Future<void> setSpeed(double speed) {
    _clock.set(position);
    _speed = speed;
    return _set('speed', speed.toStringAsFixed(4));
  }

  @override
  Widget view({int priority = 0, int order = 0, bool active = true}) => mkv.Video(
    key: ValueKey(_controller),
    controller: _controller,
    controls: mkv.NoVideoControls,
    fill: const Color(0x00000000),
    wakelock: false,
    pauseUponEnteringBackgroundMode: false,
    filterQuality: FilterQuality.medium,
  );

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final loading = _loading;
    _loading = null;
    if (loading != null && !loading.isCompleted) {
      loading.future.ignore();
      loading.completeError(const SoundException('interrupted'));
    }
    await _started.then<void>((_) {}, onError: (_) {});
    await _native.command(['set', 'pause', 'yes']);
    await _unseen();
    await _player.dispose();
    _end?.cancel();
    _changes.dispose();
  }
}

/// Once a frame without it is drawn. Flutter's raster thread draws the last
/// frame again as textures change, and on macOS it reads a texture that's
/// unregistered meanwhile from memory that's been freed, so it has to have
/// left the screen first. A window that isn't drawn has no such frames.
Future<void> _unseen() async {
  final binding = WidgetsBinding.instance;
  // The frame being built, if one is, may show it still; the next doesn't.
  for (var i = 0; i < 2; i++) {
    await binding.endOfFrame.timeout(const Duration(seconds: 1), onTimeout: () {});
  }
  final frame = PlatformDispatcher.instance.frameData.frameNumber;
  final drawn = Completer<void>();
  void timed(List<FrameTiming> timings) {
    if (!drawn.isCompleted && timings.any((t) => t.frameNumber >= frame)) drawn.complete();
  }

  binding.addTimingsCallback(timed);
  await drawn.future.timeout(const Duration(seconds: 2), onTimeout: () {});
  binding.removeTimingsCallback(timed);
}

Picture openPicture() => MpvPicture();

/// Not on Windows on Arm, where media_kit_video builds without its renderer
/// (windows/CMakeLists.txt).
final drawsPictures = Abi.current() != Abi.windowsArm64;

/// libmpv has a decoder for each.
bool playsCodec(PictureCodec codec) => true;

/// libmpv starts any of YouTube's files partway as fast as the next.
const codecOrder = PictureCodec.values;

/// Whether libmpv decodes these in hardware nowhere on this platform.
bool get appleDecoders => Platform.isMacOS || Platform.isIOS;
