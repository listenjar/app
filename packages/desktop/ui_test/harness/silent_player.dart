// What plays sound, for UI tests: it loads anything at once, a file or what a
// server listens for, as ten minutes long and plays it to nobody. What it was
// told to load is in [loaded].
import 'dart:async';
import 'dart:io';

import 'package:desktop/config.dart';
import 'package:desktop/sound.dart';

import 'harness.dart' show Backend;

/// The port that [port] on this machine stands for in UI tests: the app's
/// API is the test's backend.
int localPort(int port) => port == devConfig.api.port ? Backend.current!.port : port;

final class SilentSound implements Sound {
  SilentSound() {
    _current = this;
  }

  static const _length = Duration(minutes: 10);
  static SilentSound? _current;

  /// What was loaded, in order.
  static final loaded = <Uri>[];

  final _changes = StreamController<void>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _states = StreamController<SoundState>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _buffers = StreamController<Duration>.broadcast();

  @override
  bool playing = false;
  @override
  double speed = 1;
  @override
  SoundState state = SoundState.idle;
  @override
  Duration position = Duration.zero;
  @override
  Duration get buffered => _length;
  @override
  Duration? duration;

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
  static final _errors = StreamController<Object>.broadcast();

  /// What libmpv says when its connection is gone.
  static void fail() => _errors.add(const SoundException('loading failed', transient: true));

  /// Reaches the end of the loaded episode, as libmpv does at EOF.
  static Future<void> complete() async {
    final sound = _current;
    if (sound == null) return;
    await sound.seek(_length);
    await Future<void>.delayed(Duration.zero);
    sound._play(false);
    sound._to(SoundState.completed);
  }

  void _to(SoundState to) {
    state = to;
    _states.add(to);
    _changes.add(null);
  }

  @override
  Future<void> load(Uri url, {required Duration from}) async {
    loaded.add(url);
    try {
      if (!url.isScheme('file')) (await Socket.connect(url.host, localPort(url.port))).destroy();
    } on SocketException {
      // As libmpv says it.
      throw const SoundException('loading failed', transient: true);
    }
    duration = _length;
    _durations.add(_length);
    await seek(from);
    _to(SoundState.ready);
  }

  void _play(bool play) {
    if (playing == play) return;
    playing = play;
    _playing.add(play);
    _changes.add(null);
  }

  @override
  Future<void> play() async => _play(true);
  @override
  Future<void> pause() async => _play(false);
  @override
  Future<void> stop() async {
    _play(false);
    _to(SoundState.idle);
  }

  @override
  Future<void> seek(Duration position, {Future<void>? until}) async {
    final waiting = _held = until == null ? null : Object();
    if (state == SoundState.ready || state == SoundState.buffering) _to(waiting == null ? SoundState.ready : SoundState.buffering);
    this.position = position;
    _positions.add(position);
    if (until == null) return;
    unawaited(until.then((_) {
      if (identical(_held, waiting) && state == SoundState.buffering) _to(SoundState.ready);
    }));
  }

  /// The wait the last seek came with.
  Object? _held;

  @override
  Future<void> setSpeed(double speed) async {
    this.speed = speed;
    _changes.add(null);
  }

  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool muted) async {}
  @override
  Future<void> wake() async {}
  @override
  Future<void> dispose() async {}
}
