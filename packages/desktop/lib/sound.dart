// What plays an episode's sound, with no picture. Nothing else touches it:
// the picture has a player of its own (picture.dart) that follows this one's
// clock, and that a jump waits for ([Sound.seek]). [Player] (player.dart)
// drives it; UI tests put a silent one in its place. libmpv plays it in the
// installed apps (sound_mpv.dart), the browser's own player on the web
// (sound_web.dart).
import 'dart:async';

import 'sound_mpv.dart' if (dart.library.js_interop) 'sound_web.dart' as impl;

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

  /// Goes to [position], and plays on from there once [until] is done too:
  /// the picture, on its way to the same place. It's [SoundState.buffering]
  /// meanwhile; a newer seek, or a load, forgets the wait.
  Future<void> seek(Duration position, {Future<void>? until});
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);

  /// Silent or not, whatever the volume: for whoever tests the app.
  Future<void> setMuted(bool muted);

  /// The app was in the background, and may have been asleep there.
  Future<void> wake();
  Future<void> dispose();
}

/// The platform's player; where it has none, one that says so on each play.
Sound openSound() => impl.openSound();

/// Whether the platform's players play HLS.
final bool playsHls = impl.playsHls;

/// Where there's no player.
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
  Future<void> load(Uri url, {required Duration from}) async => throw const SoundException(impl.noSound);
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> seek(Duration position, {Future<void>? until}) async {}
  @override
  Future<void> setSpeed(double speed) async => this.speed = speed;
  @override
  Future<void> setVolume(double volume) async {}
  @override
  Future<void> setMuted(bool muted) async {}
  @override
  Future<void> wake() async {}
  @override
  Future<void> dispose() async {}
}
