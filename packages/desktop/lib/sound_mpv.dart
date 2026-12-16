// The sound through libmpv (media_kit): one for the app's life. The picture
// has a libmpv of its own (picture_mpv.dart), since libmpv stops the sound for
// up to seconds whenever a video track comes on in the same player.
import 'dart:async';
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:audio_session/audio_session.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;

import 'log.dart';
import 'player_end.dart';
import 'rss.dart' show userAgent;
import 'screenshots.dart';
import 'sound.dart';

final _log = Logger('sound');

/// What [NoSound] says when asked to play.
const noSound = 'libmpv isn’t installed';

/// libmpv plays HLS.
const playsHls = true;

/// libmpv; without it (Linux, not installed) the library still opens, and
/// each play says so.
Sound openSound() {
  try {
    mk.MediaKit.ensureInitialized();
    return MpvSound();
  } catch (e) {
    _log.severe('Sound unavailable', e);
    return NoSound();
  }
}

/// [d] as libmpv takes it.
String mpvSeconds(Duration d) => (d.inMicroseconds / Duration.microsecondsPerSecond).toStringAsFixed(3);

/// Observes libmpv [observe] properties with typed formats so every value
/// arrives in `MPV_EVENT_PROPERTY_CHANGE`, rather than media_kit's
/// `observeProperty`, which calls synchronous `mpv_get_property_string` on the
/// UI thread and blocks on `mp_dispatch_lock` while VideoToolbox decodes.
///
/// Properties media_kit already observes (`time-pos`, `duration`,
/// `demuxer-cache-time`, `paused-for-cache`, `eof-reached`) arrive here without
/// being passed in [observe].
Future<void> observeMpvProperties(
  mk.NativePlayer native,
  Map<String, int> observe,
  void Function(String name, int format, Pointer<Void> data) onChange,
) async {
  await native.observeEvent(mpv.mpv_event_id.MPV_EVENT_PROPERTY_CHANGE, (event) async {
    final prop = event.ref.data.cast<mpv.mpv_event_property>().ref;
    if (prop.name != nullptr) onChange(prop.name.cast<Utf8>().toDartString(), prop.format, prop.data);
  });
  final ctx = Pointer<mpv.mpv_handle>.fromAddress(await native.handle);
  for (final MapEntry(key: property, value: format) in observe.entries) {
    final name = property.toNativeUtf8();
    try {
      native.mpv.mpv_observe_property(ctx, 0, name.cast(), format);
    } finally {
      calloc.free(name);
    }
  }
}

/// A seconds property from `MPV_EVENT_PROPERTY_CHANGE`; null when unavailable.
Duration? mpvDurationData(int format, Pointer<Void> data) {
  if (format != mpv.mpv_format.MPV_FORMAT_DOUBLE || data == nullptr) return null;
  final s = data.cast<Double>().value;
  return s.isFinite ? Duration(microseconds: (s * Duration.microsecondsPerSecond).round()) : null;
}

/// A flag property from `MPV_EVENT_PROPERTY_CHANGE`.
bool mpvFlagData(int format, Pointer<Void> data) =>
  format == mpv.mpv_format.MPV_FORMAT_FLAG && data != nullptr && data.cast<Int32>().value != 0;

/// An integer property from `MPV_EVENT_PROPERTY_CHANGE`; null when unavailable.
int? mpvIntData(int format, Pointer<Void> data) =>
  format == mpv.mpv_format.MPV_FORMAT_INT64 && data != nullptr ? data.cast<Int64>().value : null;

/// A string property from `MPV_EVENT_PROPERTY_CHANGE`; empty when unavailable.
String mpvStringData(int format, Pointer<Void> data) {
  if (format != mpv.mpv_format.MPV_FORMAT_STRING || data == nullptr) return '';
  final value = data.cast<Pointer<Utf8>>().value;
  return value == nullptr ? '' : value.toDartString();
}

/// How long libmpv waits for [url], in seconds: for the stream server, longer
/// than it takes to give up.
String mpvTimeout(Uri url) => url.host == '127.0.0.1' ? '60' : '20';

/// [url] as libmpv takes it.
String mpvUrl(Uri url) => url.isScheme('file') ? url.toFilePath() : url.toString();

/// Where something playing is, between what libmpv last said and now.
final class MpvClock {
  Duration _at = Duration.zero;
  final _since = Stopwatch();

  /// libmpv says it several times a second; no further ahead than this.
  static const _most = Duration(seconds: 1);

  void set(Duration at) {
    _at = at;
    _since
      ..reset()
      ..start();
  }

  Duration at({required bool running, required double speed}) {
    if (!running) return _at;
    final since = _since.elapsed < _most ? _since.elapsed : _most;
    return _at + since * speed;
  }
}

final class MpvSound implements Sound {
  MpvSound() {
    _ready = _start();
    unawaited(_session());
  }

  final _player = mk.Player(
    configuration: const mk.PlayerConfiguration(
      title: 'Listenjar',
      // Less than an hour of sound, with what's behind it to seek back into.
      bufferSize: 8 << 20,
      // audio_session has it.
      iosManageAudioSession: false,
    ),
  );
  late final Future<void> _ready;
  mk.NativePlayer get _native => _player.platform! as mk.NativePlayer;
  PlayerEnd? _end;

  final _subscriptions = <StreamSubscription<Object?>>[];
  final _changes = StreamController<void>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _states = StreamController<SoundState>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _buffers = StreamController<Duration>.broadcast();
  final _errors = StreamController<Object>.broadcast();
  final _clock = MpvClock();

  /// How many times libmpv has said where it is.
  int _moves = 0;

  bool _wanted = false;
  bool _waiting = false;
  bool _seeking = false;
  double _speed = 1;
  SoundState _state = SoundState.idle;
  Duration _buffered = Duration.zero;
  Duration? _duration;

  /// The load in flight: done when libmpv has opened its file.
  Completer<void>? _loading;

  /// Loads so far. libmpv ends the file before with an event of its own,
  /// which must not end this one.
  int _loads = 0;

  /// The audio session's interruption paused it, so its end plays it on.
  bool _interrupted = false;

  Future<void> _start() async {
    _end = await PlayerEnd.of(_native);
    for (final (name, value) in const [
      // Not the whole file: libmpv would read an hour ahead, and with a
      // video file, whose picture it drops, all of it.
      ('cache-secs', '300'),
      ('cache-on-disk', 'no'),
      ('audio-client-name', 'Listenjar'),
      ('user-agent', userAgent),
    ]) {
      await _native.setProperty(name, value);
    }
    // media_kit's libmpv for the iOS Simulator has no way to make a sound.
    if (Platform.resolvedExecutable.contains('/CoreSimulator/')) await _native.setProperty('ao', 'null');
    // Taking the site's screenshots plays real episodes: silently.
    if (screenshots) await _native.setProperty('mute', 'yes');
    await observeMpvProperties(_native, const {'seeking': mpv.mpv_format.MPV_FORMAT_FLAG}, (name, format, data) {
      switch (name) {
        case 'time-pos':
          final at = mpvDurationData(format, data);
          if (at == null || _loading != null) return;
          _moves++;
          _clock.set(at);
          // While advancing, [_positionTimer] drives UI listeners at 5 Hz
          // rather than on every audio frame (~40 Hz).
          if (!_advancing) _positions.add(position);
        case 'duration':
          final d = mpvDurationData(format, data);
          if (d == null || d <= Duration.zero || _loading != null || d == _duration) return;
          _duration = d;
          _durations.add(d);
          _changed();
        case 'demuxer-cache-time':
          final b = mpvDurationData(format, data);
          if (b == null) return;
          _buffered = b;
          _buffers.add(_buffered);
        case 'paused-for-cache':
          _waiting = mpvFlagData(format, data);
          _settle();
        case 'seeking':
          final was = _seeking;
          _seeking = mpvFlagData(format, data);
          _settle();
          if (was && !_seeking) _positions.add(position);
        case 'eof-reached':
          if (!mpvFlagData(format, data) || _loading != null || _state == SoundState.idle) return;
          _to(SoundState.completed);
      }
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_FILE_LOADED, (_) async {
      final loading = _loading;
      _loading = null;
      // Paused, or not, while it was opening.
      unawaited(_native.command(['set', 'pause', _wanted ? 'no' : 'yes']));
      _to(SoundState.buffering);
      _settle();
      if (loading != null && !loading.isCompleted) loading.complete();
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_END_FILE, (event) async {
      final end = event.ref.data.cast<mpv.mpv_event_end_file>().ref;
      // The file before, replaced or stopped, ends too.
      if (end.reason != mpv.mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) return;
      final said = _native.mpv.mpv_error_string(end.error).cast<Utf8>().toDartString();
      final failure = SoundException(said, transient: end.error == mpv.mpv_error.MPV_ERROR_LOADING_FAILED);
      _log.info('libmpv: $said (${end.error})');
      final loading = _loading;
      _loading = null;
      _to(SoundState.idle);
      if (loading != null && !loading.isCompleted) {
        loading.completeError(failure);
      } else {
        _errors.add(failure);
      }
    });
    _positionTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_advancing) _positions.add(position);
    });
  }

  Timer? _positionTimer;
  bool get _advancing => _wanted && _state == SoundState.ready;

  void _changed() => _changes.add(null);

  void _to(SoundState state) {
    if (_state == state) return;
    // The clock stops where it is.
    final at = position;
    _state = state;
    if (state != SoundState.loading) _clock.set(at);
    _states.add(state);
    _changed();
  }

  /// [_state] as what libmpv last said has it, once a file is loaded.
  void _settle() {
    if (_loading != null || _state == SoundState.idle) return;
    if (_state == SoundState.completed && !_seeking) return;
    _to(_waiting || _seeking ? SoundState.buffering : SoundState.ready);
  }

  /// Pauses when a call or another app takes the sound, and plays on after
  /// it; pauses when headphones come out.
  Future<void> _session() async {
    final session = await AudioSession.instance;
    _subscriptions
      ..add(session.becomingNoisyEventStream.listen((_) => unawaited(pause())))
      ..add(session.interruptionEventStream.listen((event) {
        switch ((event.begin, event.type)) {
          case (true, AudioInterruptionType.pause || AudioInterruptionType.unknown):
            if (!_wanted) return;
            unawaited(pause());
            _interrupted = true;
          case (false, AudioInterruptionType.pause):
            if (_interrupted) unawaited(play());
            _interrupted = false;
          case (false, AudioInterruptionType.unknown):
            _interrupted = false;
          // Speech never ducks (AudioSessionConfiguration.speech).
          case (_, AudioInterruptionType.duck):
            break;
        }
      }));
  }

  @override
  bool get playing => _wanted;
  @override
  double get speed => _speed;
  @override
  SoundState get state => _state;
  @override
  Duration get buffered => _buffered;
  @override
  Duration? get duration => _duration;
  @override
  Duration get position {
    final at = _clock.at(running: _advancing && !_seeking, speed: _speed);
    return switch (_duration) {
      final d? when at > d => d,
      _ => at,
    };
  }

  @override
  Stream<void> get changes => _changes.stream;
  @override
  Stream<bool> get playingStream => _playing.stream;
  @override
  Stream<SoundState> get stateStream => _states.stream;
  @override
  Stream<Duration> get durationStream => _durations.stream;
  @override
  Stream<Duration> get positionStream => _positions.stream;
  @override
  Stream<Duration> get bufferedStream => _buffers.stream;
  @override
  Stream<Object> get errors => _errors.stream;

  @override
  Future<void> load(Uri url, {required Duration from}) async {
    final number = ++_loads;
    _interrupt();
    await _ready;
    if (number != _loads) throw const SoundException('interrupted');
    final loading = _loading = Completer();
    _duration = null;
    _buffered = Duration.zero;
    _waiting = _seeking = false;
    _clock.set(from);
    _to(SoundState.loading);
    await _native.setProperty('network-timeout', mpvTimeout(url));
    await _player.open(mk.Media(mpvUrl(url), start: from), play: _wanted);
    await loading.future;
  }

  void _interrupt() {
    final loading = _loading;
    _loading = null;
    if (loading != null && !loading.isCompleted) loading.completeError(const SoundException('interrupted'));
  }

  /// Takes the sound from other apps; false when the system won't give it,
  /// as iOS won't during a call: it stays paused then.
  Future<bool> _activate() async {
    try {
      return await (await AudioSession.instance).setActive(true);
    } on PlatformException catch (e) {
      _log.info('The system gave no audio session: $e');
      return false;
    }
  }

  @override
  Future<void> play() async {
    _interrupted = false;
    if (_wanted) return;
    if (!await _activate()) return;
    _want(true);
    await _ready;
    if (_wanted && _state != SoundState.idle) await _native.command(['set', 'pause', 'no']);
  }

  @override
  Future<void> pause() async {
    _interrupted = false;
    if (!_wanted) return;
    _want(false);
    _positions.add(position);
    await _ready;
    if (!_wanted) await _native.command(['set', 'pause', 'yes']);
  }

  void _want(bool playing) {
    final at = position;
    _wanted = playing;
    _clock.set(at);
    _playing.add(playing);
    _changed();
  }

  @override
  Future<void> stop() async {
    _loads++;
    _interrupt();
    if (_wanted) _want(false);
    _duration = null;
    _buffered = Duration.zero;
    _to(SoundState.idle);
    _clock.set(Duration.zero);
    await _ready;
    await _player.stop();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_state == SoundState.idle || _loading != null) return;
    _seeking = true;
    _clock.set(position);
    _settle();
    _positions.add(position);
    await _native.command(['seek', mpvSeconds(position), 'absolute+exact']);
  }

  @override
  Future<void> setSpeed(double speed) async {
    final at = position;
    _speed = speed;
    _clock.set(at);
    await _ready;
    await _native.command(['set', 'speed', '$speed']);
    _changed();
  }

  @override
  Future<void> setVolume(double volume) async {
    await _ready;
    await _player.setVolume(volume * 100);
  }

  @override
  Future<void> setMuted(bool muted) async {
    await _ready;
    await _native.command(['set', 'mute', muted ? 'yes' : 'no']);
  }

  /// Between hearing that it should be moving and taking it for stuck.
  static const _stuck = Duration(seconds: 2);

  /// iOS deactivates the audio session of an app it suspends, and libmpv's
  /// output, which it stopped, doesn't start again by itself.
  @override
  Future<void> wake() async {
    if (!Platform.isIOS || !_wanted) return;
    if (!await _activate()) return;
    final moves = _moves;
    await Future<void>.delayed(_stuck);
    if (!_advancing || _moves != moves) return;
    _log.info('The sound stands still after the app was away; starting it again');
    await _native.command(['set', 'pause', 'yes']);
    if (_wanted) await _native.command(['set', 'pause', 'no']);
  }

  @override
  Future<void> dispose() async {
    _loads++;
    _interrupt();
    _positionTimer?.cancel();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _player.dispose();
    _end?.cancel();
  }
}
