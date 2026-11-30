// What draws an episode's picture: a libmpv (media_kit) of its own, without
// sound, which [Watch] (watch.dart) keeps in step with the sound's
// (sound.dart). It's made when there's a picture to see and gone when there
// isn't, so listening costs nothing of it. UI tests put one that draws
// nothing in its place.
import 'dart:async';
import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:ui' show FrameTiming, PlatformDispatcher;

import 'package:flutter/widgets.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:media_kit_video/media_kit_video.dart' as mkv;

import 'log.dart';
import 'player_end.dart';
import 'rss.dart' show userAgent;
import 'sound.dart';

final _log = Logger('picture');

abstract class Picture {
  /// Anything below changed, but the position.
  Listenable get changes;

  /// Has a frame to show.
  bool get ready;

  /// Opened; until then nothing below is said of it.
  bool get loaded;
  bool get seeking;

  /// At its end.
  bool get ended;
  Duration get position;

  /// The picture's size, once known.
  Size? get size;

  /// Whether the hardware decodes it; null until it says.
  bool? get hardware;

  /// What's fetched past [position].
  Duration get ahead;

  /// Bytes a second, while it's fetching.
  double? get fetching;

  /// Frames it couldn't show in time, since it loaded.
  int get dropped;

  /// Loads [url], paused at [from].
  Future<void> load(Uri url, {required Duration from});
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);

  /// Draws it, as large as its box lets it.
  Widget view();
  Future<void> dispose();
}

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
      ('user-agent', userAgent),
    ]) {
      await _native.setProperty(name, value);
    }
    Future<void> observe(String name, void Function(String value) said) => _native.observeProperty(name, (value) async {
      if (!_disposed) said(value);
    });
    await observe('time-pos', (value) {
      final at = mpvDuration(value);
      if (at != null && _loading == null) _clock.set(at);
    });
    await observe('seeking', (value) {
      seeking = value == 'yes';
      _changed();
    });
    await observe('eof-reached', (value) {
      ended = value == 'yes';
      _changed();
    });
    await observe('hwdec-current', (value) {
      hardware = switch (value) {
        '' => null,
        'no' => false,
        _ => true,
      };
      _changed();
    });
    await observe('demuxer-cache-duration', (value) => ahead = mpvDuration(value) ?? Duration.zero);
    await observe('demuxer-cache-idle', (value) => _idle = value == 'yes');
    await observe('cache-speed', (value) => _speedSeen = double.tryParse(value));
    await observe('frame-drop-count', (value) => dropped = int.tryParse(value) ?? 0);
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
    if (!_disposed) await _native.setProperty(name, value);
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
  Widget view() => mkv.Video(
    controller: _controller,
    controls: mkv.NoVideoControls,
    fill: const Color(0x00000000),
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
    await _native.setProperty('pause', 'yes');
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

/// Whether libmpv decodes these in hardware nowhere on this platform, so
/// they're only for who asks for them (a sharpness pinned).
bool get appleDecoders => Platform.isMacOS || Platform.isIOS;
