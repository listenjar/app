// What plays an episode's sound: one libmpv (media_kit) for the app's life,
// with no picture. Nothing else touches it: the picture has a player of its
// own (picture.dart) that follows this one's clock, since libmpv stops the
// sound for up to seconds whenever a video track comes on in the same player.
// [Player] (player.dart) drives it; UI tests put a silent one in its place.
import 'dart:async';
import 'dart:ffi';
import 'dart:io' show Platform;

import 'package:audio_session/audio_session.dart';
import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;

import 'log.dart';
import 'player_end.dart';
import 'rss.dart' show userAgent;

final _log = Logger('sound');

enum SoundState { idle, loading, buffering, ready, completed }

/// The sound couldn't be opened or went on failing.
final class SoundException implements Exception {
  const SoundException(this.message, {this.transient = false});
  final String message;

  /// The network, as far as libmpv says: the next try may not meet it.
  final bool transient;
  @override
  String toString() => message;
}

abstract class Sound {
  /// Whether the listener wants it playing, loading and ended included.
  bool get playing;
  double get speed;
  SoundState get state;
  Duration get position;
  Duration get buffered;
  Duration? get duration;

  /// Anything above but [position] changed.
  Stream<void> get changes;
  Stream<bool> get playingStream;
  Stream<SoundState> get stateStream;
  Stream<Duration> get durationStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get bufferedStream;

  /// Loading failed after [load] was done with it.
  Stream<Object> get errors;

  /// Loads [url], paused unless [playing], at [from]. A newer load
  /// interrupts it with an error.
  Future<void> load(Uri url, {required Duration from});
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);

  /// The app was in the background, and may have been asleep there.
  Future<void> wake();
  Future<void> dispose();
}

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

/// A property libmpv says in seconds; null when it has none.
Duration? mpvDuration(String value) => switch (double.tryParse(value)) {
  final s? when s.isFinite => Duration(microseconds: (s * Duration.microsecondsPerSecond).round()),
  _ => null,
};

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
    await _native.observeProperty('time-pos', (value) async {
      final at = mpvDuration(value);
      if (at == null || _loading != null) return;
      _moves++;
      _clock.set(at);
      _positions.add(position);
    });
    await _native.observeProperty('duration', (value) async {
      final d = mpvDuration(value);
      if (d == null || d <= Duration.zero || _loading != null || d == _duration) return;
      _duration = d;
      _durations.add(d);
      _changed();
    });
    await _native.observeProperty('demuxer-cache-time', (value) async {
      _buffered = mpvDuration(value) ?? _buffered;
      _buffers.add(_buffered);
    });
    await _native.observeProperty('paused-for-cache', (value) async {
      _waiting = value == 'yes';
      _settle();
    });
    await _native.observeProperty('seeking', (value) async {
      _seeking = value == 'yes';
      _settle();
    });
    await _native.observeProperty('eof-reached', (value) async {
      if (value != 'yes' || _loading != null || _state == SoundState.idle) return;
      _to(SoundState.completed);
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_FILE_LOADED, (_) async {
      final loading = _loading;
      _loading = null;
      // Paused, or not, while it was opening.
      unawaited(_native.setProperty('pause', _wanted ? 'no' : 'yes'));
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

  @override
  Future<void> play() async {
    _interrupted = false;
    if (_wanted) return;
    if (!await (await AudioSession.instance).setActive(true)) return;
    _want(true);
    await _ready;
    if (_wanted && _state != SoundState.idle) await _native.setProperty('pause', 'no');
  }

  @override
  Future<void> pause() async {
    _interrupted = false;
    if (!_wanted) return;
    _want(false);
    await _ready;
    if (!_wanted) await _native.setProperty('pause', 'yes');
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
    await _native.setProperty('speed', '$speed');
    _changed();
  }

  @override
  Future<void> setVolume(double volume) async {
    await _ready;
    await _player.setVolume(volume * 100);
  }

  /// Between hearing that it should be moving and taking it for stuck.
  static const _stuck = Duration(seconds: 2);

  /// iOS deactivates the audio session of an app it suspends, and libmpv's
  /// output, which it stopped, doesn't start again by itself.
  @override
  Future<void> wake() async {
    if (!Platform.isIOS || !_wanted) return;
    if (!await (await AudioSession.instance).setActive(true)) return;
    final moves = _moves;
    await Future<void>.delayed(_stuck);
    if (!_advancing || _moves != moves) return;
    _log.info('The sound stands still after the app was away; starting it again');
    await _native.setProperty('pause', 'yes');
    if (_wanted) await _native.setProperty('pause', 'no');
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

/// Where there's no libmpv.
final class NoSound implements Sound {
  @override
  bool get playing => false;
  @override
  double speed = 1;
  @override
  SoundState get state => SoundState.idle;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get buffered => Duration.zero;
  @override
  Duration? get duration => null;
  @override
  Stream<void> get changes => const Stream.empty();
  @override
  Stream<bool> get playingStream => const Stream.empty();
  @override
  Stream<SoundState> get stateStream => const Stream.empty();
  @override
  Stream<Duration> get durationStream => const Stream.empty();
  @override
  Stream<Duration> get positionStream => const Stream.empty();
  @override
  Stream<Duration> get bufferedStream => const Stream.empty();
  @override
  Stream<Object> get errors => const Stream.empty();
  @override
  Future<void> load(Uri url, {required Duration from}) async => throw const SoundException('libmpv isn’t installed');
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setSpeed(double speed) async => this.speed = speed;
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> wake() async {}
  @override
  Future<void> dispose() async {}
}
