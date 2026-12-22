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

/// What [MpvPicture] has loaded.
sealed class _Film {
  const _Film();
}

final class _NoFilm extends _Film {
  const _NoFilm();
}

/// libmpv is opening it: [done] once it has.
final class _Opening extends _Film {
  _Opening() {
    done.future.ignore();
  }
  final done = Completer<void>();
}

final class _Open extends _Film {
  /// Its first frame is drawn.
  bool drawn = false;
  bool ended = false;
}

/// Disposed, for good.
final class _Gone extends _Film {
  const _Gone();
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
  _Film _film = const _NoFilm();
  bool _running = false;
  double _speed = 1;

  @override
  Listenable get changes => _changes;
  @override
  bool get ready => switch (_film) {
    _Open(:final drawn) => drawn,
    _NoFilm() || _Opening() || _Gone() => false,
  };
  @override
  bool get loaded => _film is _Open;
  @override
  bool get seeking => _seek.going;
  late final _seek = MpvSeek(_changed);
  @override
  bool get ended => switch (_film) {
    _Open(:final ended) => ended,
    _NoFilm() || _Opening() || _Gone() => false,
  };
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
    if (_film is! _Gone) _changes.changed();
  }

  /// Puts [next] in the place of what's loaded; a load it interrupts fails.
  void _replace(_Film next) {
    if (_film case _Opening(:final done)) done.completeError(const SoundException('interrupted'));
    _film = next;
    _seek.cancel();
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
    await _native.command(mpvOneSegment);
    await MpvSeek.observe(_native, _seek);
    await observeMpvProperties(_native, const {
      'hwdec-current': mpv.mpv_format.MPV_FORMAT_STRING,
      'demuxer-cache-duration': mpv.mpv_format.MPV_FORMAT_DOUBLE,
      'demuxer-cache-idle': mpv.mpv_format.MPV_FORMAT_FLAG,
      'cache-speed': mpv.mpv_format.MPV_FORMAT_INT64,
      'frame-drop-count': mpv.mpv_format.MPV_FORMAT_INT64,
    }, (name, format, data) {
      if (_film is _Gone) return;
      switch (name) {
        case 'time-pos':
          final at = mpvDurationData(format, data);
          if (at != null && loaded && _seek.at(at)) _clock.set(at);
        case 'eof-reached':
          final now = mpvFlagData(format, data);
          if (_film case final _Open film when film.ended != now) {
            film.ended = now;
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
      final opening = _film;
      if (opening is! _Opening) return;
      _film = _Open();
      _changed();
      opening.done.complete();
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_END_FILE, (event) async {
      final end = event.ref.data.cast<mpv.mpv_event_end_file>().ref;
      if (end.reason != mpv.mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) return;
      final opening = _film;
      if (opening is! _Opening) return;
      _film = const _NoFilm();
      opening.done.completeError(
        SoundException('libmpv ${end.error}', transient: end.error == mpv.mpv_error.MPV_ERROR_LOADING_FAILED),
      );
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
    if (_film is _Gone) return;
    final opening = _Opening();
    _replace(opening);
    _clock.set(from);
    await _native.setProperty('network-timeout', mpvTimeout(url));
    if (identical(_film, opening)) await _player.open(mk.Media(mpvUrl(url), start: from), play: false);
    await opening.done.future;
    unawaited(_firstFrame());
  }

  Future<void> _firstFrame() async {
    try {
      await _controller.waitUntilFirstFrameRendered;
    } catch (e, stack) {
      _log.warning('No picture', e, stack);
      return;
    }
    if (_film case final _Open film) {
      film.drawn = true;
      _changed();
    }
  }

  Future<void> _set(String name, String value) async {
    if (_film is! _Gone) await _native.command(['set', name, value]);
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
    if (!loaded) return;
    _seek.start(position);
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
    if (_film is _Gone) return;
    _replace(const _Gone());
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
