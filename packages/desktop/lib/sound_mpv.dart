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
import 'sound.dart';

final _log = Logger('sound');

/// What [NoSound] says when asked to play.
const noSound = 'libmpv didn’t load';

/// libmpv plays HLS.
const playsHls = true;

/// Loads the libmpv the app comes with (packages/libmpv). On Linux by the name
/// it has: media_kit would try others first, and find a system's own.
void loadLibmpv() => mk.MediaKit.ensureInitialized(libmpv: Platform.isLinux ? 'libmpv.so.2' : null);

/// libmpv; should it fail to load, the library still opens, and each play
/// says so.
Sound openSound() {
  try {
    loadLibmpv();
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

/// Has FFmpeg open an HLS stream's segments one after another. It would open
/// the next beside the one it plays, and read neither until both answer: after
/// a jump, that's twice the wait. StreamServer fetches it meanwhile.
const mpvOneSegment = ['change-list', 'demuxer-lavf-o', 'append', 'http_multiple=0'];

/// Where libmpv is with the seek it was last told to make ([MpvSeek]).
sealed class _Trip {
  const _Trip();
}

/// With none: it's where it says it is.
final class _Settled extends _Trip {
  const _Settled();
}

/// With one of its own: to where a file was opened at.
final class _Opens extends _Trip {
  const _Opens();
}

/// With one it was told to make, [to] somewhere.
sealed class _Sent extends _Trip {
  _Sent(this.to, this.at, [this.rest]);
  final Duration to;

  /// Where it has said it is since; null until it does.
  Duration? at;

  /// Until that's taken for as near as it gets.
  final Timer? rest;

  bool get near => switch (at) {
    final at? => (at - to).abs() <= MpvSeek._near,
    null => false,
  };
}

/// It hasn't left yet: it may finish the seek before this one first.
final class _Told extends _Sent {
  _Told(super.to, super.at, [super.rest]);
}

/// On its way.
final class _Away extends _Sent {
  _Away(super.to, super.at);
}

/// It plays again, but doesn't say it's there.
final class _Arrived extends _Sent {
  _Arrived(super.to, super.at, super.rest);
}

/// Whether libmpv has got where it was last told to go, by the events it
/// sends as it leaves and as it plays again: its `seeking` property is over
/// before anyone hears of it when what's there was fetched already.
///
/// An arrival may be the seek's before, which it finishes first when the next
/// comes within 0.3 s. So it's there once it has left since it was told to,
/// has arrived, and is where it was told to go. Where it says it is doesn't
/// do alone: that's where it's going from the moment it leaves.
final class MpvSeek {
  MpvSeek(this._landed);

  /// Hears each time it gets there.
  final void Function() _landed;
  _Trip _trip = const _Settled();

  /// A frame may be a little off what was asked for.
  static const _near = Duration(seconds: 1);

  /// Arrived for this long, it's as near as it gets: a picture whose frames
  /// are far apart, or that ends sooner than the sound.
  static const _rest = Duration(milliseconds: 400);

  bool get going => _trip is! _Settled;

  static Future<void> observe(mk.NativePlayer native, MpvSeek seek) async {
    await native.observeEvent(mpv.mpv_event_id.MPV_EVENT_SEEK, (_) async => seek._leaves());
    await native.observeEvent(mpv.mpv_event_id.MPV_EVENT_PLAYBACK_RESTART, (_) async => seek._arrives());
  }

  void start(Duration to) => _enter(_Told(to, null));
  void cancel() => _enter(const _Settled());

  void _enter(_Trip next) {
    if (_trip case _Sent(:final rest?)) rest.cancel();
    _trip = next;
  }

  void _leaves() => _enter(switch (_trip) {
    _Settled() || _Opens() => const _Opens(),
    _Sent(:final to, :final at) => _Away(to, at),
  });

  void _arrives() {
    switch (_trip) {
      case _Settled() || _Opens():
        _land();
      case _Away(near: true):
        _land();
      case _Away(:final to, :final at):
        _enter(_Arrived(to, at, Timer(_rest, _land)));
      case _Told(:final to, :final at, rest: null):
        _enter(_Told(to, at, Timer(_rest, _land)));
      case _Told() || _Arrived():
        break;
    }
  }

  /// Hears libmpv's `time-pos`; whether that's where it was told to go, or
  /// it's going nowhere.
  bool at(Duration at) {
    switch (_trip) {
      case _Settled() || _Opens():
        return true;
      case final _Sent sent:
        sent.at = at;
        if (!sent.near) return false;
        if (sent is _Arrived) _land();
        return true;
    }
  }

  void _land() {
    _enter(const _Settled());
    _landed();
  }
}

/// What [MpvSound] has loaded.
sealed class _File {
  const _File();
}

final class _NoFile extends _File {
  const _NoFile();
}

/// libmpv is opening it: [done] once it has.
final class _Opening extends _File {
  _Opening() {
    done.future.ignore();
  }
  final done = Completer<void>();
}

final class _Open extends _File {
  _Turn turn = const _Stands();

  /// It played to its end, and hasn't been sent anywhere since.
  bool ended = false;
}

/// Whether libmpv is let play the file.
sealed class _Turn {
  const _Turn();
}

final class _Runs extends _Turn {
  const _Runs();
}

/// Paused.
final class _Stands extends _Turn {
  const _Stands();
}

/// Paused until the picture is where the listener jumped, whether or not the
/// listener wants it playing.
final class _Waits extends _Turn {}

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

  /// Whether the listener wants it playing, whatever there is to play.
  bool _wanted = false;
  _File _file = const _NoFile();

  /// Why FFmpeg last couldn't reach [_opened], where the end of the file says
  /// "loading failed". libmpv tells it after that end as often as before, so
  /// it's kept while the same address is tried again. The reason alone: the
  /// rest of the line names the host, and so the podcast. Null too when the
  /// host answered with an error: FFmpeg only warns of that, and media_kit
  /// can't read a warning whose words, the host's own, aren't UTF-8.
  String? _complaint;
  Uri? _opened;
  static final _reason = RegExp(r'TLS/SSL session: -?\d+|resolve hostname|(?<=: )[A-Za-z][A-Za-z ]+$');

  /// What was fetched has run out, libmpv says.
  bool _starved = false;
  late final _seek = MpvSeek(() {
    _settle();
    _positions.add(position);
  });

  double _speed = 1;
  SoundState _state = SoundState.idle;
  Duration _buffered = Duration.zero;
  Duration? _duration;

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
    await _native.command(mpvOneSegment);
    _subscriptions.add(_player.stream.log.listen((line) {
      if (line.prefix == 'ffmpeg') _complaint = _reason.firstMatch(line.text.trim())?[0] ?? _complaint;
    }));
    await MpvSeek.observe(_native, _seek);
    await observeMpvProperties(_native, const {}, (name, format, data) {
      switch (name) {
        case 'time-pos':
          final at = mpvDurationData(format, data);
          if (at == null || _file is! _Open) return;
          _moves++;
          // Where it was, or was going, before the last seek.
          if (!_seek.at(at)) return;
          _clock.set(at);
          // While advancing, [_positionTimer] drives UI listeners at 5 Hz
          // rather than on every audio frame (~40 Hz).
          if (!_advancing) _positions.add(position);
        case 'duration':
          final d = mpvDurationData(format, data);
          if (d == null || d <= Duration.zero || _file is! _Open || d == _duration) return;
          _duration = d;
          _durations.add(d);
          _changed();
        case 'demuxer-cache-time':
          final b = mpvDurationData(format, data);
          if (b == null) return;
          _buffered = b;
          _buffers.add(_buffered);
        case 'paused-for-cache':
          _starved = mpvFlagData(format, data);
          _settle();
        case 'eof-reached':
          if (_file case final _Open file when mpvFlagData(format, data)) {
            file.ended = true;
            _settle();
          }
      }
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_FILE_LOADED, (_) async {
      final opening = _file;
      if (opening is! _Opening) return;
      final file = _file = _Open();
      // Paused, or not, while it was opening.
      if (_wanted) {
        _playOn(file);
      } else {
        unawaited(_pause(true));
      }
      _settle();
      opening.done.complete();
    });
    await _native.observeEvent(mpv.mpv_event_id.MPV_EVENT_END_FILE, (event) async {
      final end = event.ref.data.cast<mpv.mpv_event_end_file>().ref;
      // The file before, replaced or stopped, ends too.
      if (end.reason != mpv.mpv_end_file_reason.MPV_END_FILE_REASON_ERROR) return;
      final said = _native.mpv.mpv_error_string(end.error).cast<Utf8>().toDartString();
      final failure = SoundException(said, transient: end.error == mpv.mpv_error.MPV_ERROR_LOADING_FAILED, detail: _complaint);
      _log.info('libmpv: $said (${end.error}), $_complaint');
      final file = _file;
      _file = const _NoFile();
      _settle();
      if (file is _Opening) {
        file.done.completeError(failure);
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

  /// Has [state] be what [_file] and libmpv make it, and says so if it's
  /// another.
  void _settle() {
    final now = switch (_file) {
      _NoFile() => SoundState.idle,
      _Opening() => SoundState.loading,
      _Open(ended: true) => SoundState.completed,
      _Open(turn: _Waits()) => SoundState.buffering,
      _Open() => _starved || _seek.going ? SoundState.buffering : SoundState.ready,
    };
    if (_state == now) return;
    // The clock stops where it is.
    final at = position;
    _state = now;
    if (now != SoundState.loading) _clock.set(at);
    _states.add(now);
    _changed();
  }

  Future<void> _pause(bool paused) => _native.command(['set', 'pause', paused ? 'yes' : 'no']);

  /// Has libmpv go [to] somewhere in [file].
  Future<void> _send(_Open file, Duration to) {
    file.ended = false;
    _seek.start(to);
    _clock.set(to);
    _settle();
    return _native.command(['seek', mpvSeconds(to), 'absolute+exact']);
  }

  /// Plays [file] on, unless it does, or waits for the picture.
  void _playOn(_Open file) {
    switch (file.turn) {
      case _Stands():
        file.turn = const _Runs();
        unawaited(_pause(false));
      case _Runs() || _Waits():
        break;
    }
  }

  /// Puts [next] in the place of what's loaded; a load it interrupts fails.
  void _replace(_File next) {
    if (_file case _Opening(:final done)) done.completeError(const SoundException('interrupted'));
    _file = next;
    _seek.cancel();
    _starved = false;
    _duration = null;
    _buffered = Duration.zero;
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
    final at = _clock.at(running: _advancing && !_seek.going, speed: _speed);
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
    final opening = _Opening();
    _replace(opening);
    if (_opened != url) _complaint = null;
    _opened = url;
    _clock.set(from);
    _settle();
    await _ready;
    // Another load's, or none, by now: that's its error.
    if (identical(_file, opening)) await _native.setProperty('network-timeout', mpvTimeout(url));
    if (identical(_file, opening)) await _player.open(mk.Media(mpvUrl(url), start: from), play: _wanted);
    await opening.done.future;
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
    if (!_wanted) return;
    switch (_file) {
      case _NoFile():
        break;
      case _Opening():
        await _pause(false);
      case final _Open file:
        _playOn(file);
    }
  }

  @override
  Future<void> pause() async {
    _interrupted = false;
    if (!_wanted) return;
    _want(false);
    _positions.add(position);
    await _ready;
    if (_wanted) return;
    switch (_file) {
      case _NoFile() || _Open(turn: _Stands() || _Waits()):
        break;
      case _Opening():
        await _pause(true);
      case final _Open file:
        file.turn = const _Stands();
        await _pause(true);
    }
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
    if (_wanted) _want(false);
    _replace(const _NoFile());
    _settle();
    _clock.set(Duration.zero);
    await _ready;
    await _player.stop();
  }

  @override
  Future<void> seek(Duration position, {Future<void>? until}) async {
    final file = _file;
    if (file is! _Open) return;
    if (until != null) {
      if (file.turn is _Runs) unawaited(_pause(true));
      final waits = file.turn = _Waits();
      void go() {
        // Another seek's, or load's, by now.
        if (!identical(file.turn, waits) || !identical(_file, file)) return;
        file.turn = const _Stands();
        if (_wanted) _playOn(file);
        _settle();
      }

      unawaited(until.then((_) => go(), onError: (Object _) => go()));
    } else if (file.turn is _Waits) {
      file.turn = const _Stands();
      if (_wanted) _playOn(file);
    }
    final sent = _send(file, position);
    _positions.add(position);
    await sent;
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
    await _pause(true);
    if (_file case _Open(turn: _Runs())) await _pause(false);
  }

  @override
  Future<void> dispose() async {
    _replace(const _NoFile());
    _positionTimer?.cancel();
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _player.dispose();
    _end?.cancel();
  }
}
