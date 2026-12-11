// The sound in a browser: the browser's own player, one `<audio>` element for
// the tab's life, with no picture. It fetches what it plays by itself, so a
// publisher's server needn't allow this page's origin.
import 'dart:async';
import 'dart:io';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'log.dart';
import 'sound.dart';
import 'web/media.dart';

final _log = Logger('sound');

/// What [NoSound] says when asked to play.
const noSound = 'This browser can’t play sound';

/// Whether the browser's own player plays HLS, as Safari and Chrome do and
/// Firefox doesn't; the picture's is the same browser's.
final playsHls = web.HTMLAudioElement().canPlayType('application/vnd.apple.mpegurl').isNotEmpty;

Sound openSound() {
  try {
    return _BrowserSound();
  } catch (e) {
    _log.severe('Sound unavailable', e);
    return NoSound();
  }
}

/// Where [url] ends up after its redirects, asked through the app's own
/// client (web/http.dart); null when that can't be found out.
Future<Uri?> _landing(Uri url) async {
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    var at = url;
    for (var hops = 0; hops < 12; hops++) {
      final request = await http.getUrl(at)
        ..followRedirects = false
        ..headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
      final response = await request.close().timeout(const Duration(seconds: 10));
      final next = response.isRedirect ? response.headers.value(HttpHeaders.locationHeader) : null;
      unawaited(response.listen((_) {}).cancel());
      if (next == null) return response.statusCode < 400 ? at : null;
      at = at.resolve(next);
    }
    return null;
  } catch (e) {
    _log.info('Couldn’t follow its redirects: $e');
    return null;
  } finally {
    http.close(force: true);
  }
}

Duration _duration(num seconds) => Duration(microseconds: (seconds * Duration.microsecondsPerSecond).round());

final class _BrowserSound implements Sound {
  _BrowserSound() {
    _audio
      ..preload = 'auto'
      // Speed changes the pace, not the voice.
      ..preservesPitch = true;
    void on(String event, void Function() heard) => _audio.addEventListener(event, ((web.Event _) => heard()).toJS);
    on('loadedmetadata', _opened);
    on('durationchange', _durationChanged);
    on('progress', _fetched);
    on('timeupdate', () => _positions.add(position));
    on('waiting', () => _settle(waiting: true));
    on('seeking', () => _settle(waiting: true));
    on('canplay', () => _settle(waiting: false));
    on('playing', () => _settle(waiting: false));
    on('seeked', () => _settle(waiting: _audio.readyState < 3));
    on('ended', _ended);
    on('error', _failed);
    // The browser's own controls, a headset's button or another tab's sound
    // paused or played it.
    on('pause', () {
      if (_wanted && !_audio.ended && _state != SoundState.loading) _want(false);
    });
    on('play', () {
      if (!_wanted) _want(true);
    });
  }

  final _audio = web.HTMLAudioElement();
  final _changes = StreamController<void>.broadcast();
  final _playing = StreamController<bool>.broadcast();
  final _states = StreamController<SoundState>.broadcast();
  final _durations = StreamController<Duration>.broadcast();
  final _positions = StreamController<Duration>.broadcast();
  final _buffers = StreamController<Duration>.broadcast();
  final _errors = StreamController<Object>.broadcast();

  bool _wanted = false;
  double _speed = 1;
  SoundState _state = SoundState.idle;
  Duration _buffered = Duration.zero;
  Duration? _length;

  /// Where a load starts, until the browser has opened it and can seek.
  Duration _from = Duration.zero;

  /// The load in flight: done when the browser has opened it.
  Completer<void>? _loading;

  /// What the load in flight was asked to play, when it's on the network, and
  /// whether the end of its redirects has been tried in its place.
  Uri? _asked;
  bool _landed = false;

  void _changed() => _changes.add(null);

  void _to(SoundState state) {
    if (_state == state) return;
    _state = state;
    _states.add(state);
    _changed();
  }

  void _want(bool playing) {
    _wanted = playing;
    _playing.add(playing);
    _changed();
  }

  void _settle({required bool waiting}) {
    if (_loading != null || _state == SoundState.idle) return;
    if (_state == SoundState.completed && !_audio.seeking) return;
    _to(waiting ? SoundState.buffering : SoundState.ready);
  }

  void _opened() {
    final loading = _loading;
    if (loading == null) return;
    _loading = null;
    if (_from > Duration.zero) _audio.currentTime = _from.inMicroseconds / Duration.microsecondsPerSecond;
    _durationChanged();
    _to(_audio.readyState >= 3 ? SoundState.ready : SoundState.buffering);
    if (_wanted) _start();
    loading.complete();
  }

  void _durationChanged() {
    final seconds = _audio.duration;
    if (!seconds.isFinite || seconds <= 0) return;
    final length = _duration(seconds);
    if (length == _length) return;
    _length = length;
    _durations.add(length);
    _changed();
  }

  /// How far past [position] the browser has it.
  void _fetched() {
    final ranges = _audio.buffered;
    final at = _audio.currentTime;
    var ahead = Duration.zero;
    for (var i = 0; i < ranges.length; i++) {
      if (ranges.start(i) <= at && at <= ranges.end(i)) ahead = _duration(ranges.end(i));
    }
    if (ahead == _buffered) return;
    _buffered = ahead;
    _buffers.add(ahead);
    _changed();
  }

  void _ended() {
    if (_loading != null || _state == SoundState.idle) return;
    _to(SoundState.completed);
  }

  void _failed() {
    final said = _audio.error;
    // An emptied element says so too.
    if (said == null || _state == SoundState.idle) return;
    final failure = SoundException(
      said.message.isEmpty ? 'The browser couldn’t play this' : said.message,
      transient: said.code == web.MediaError.MEDIA_ERR_NETWORK,
    );
    _log.warning('The browser gave up: code ${said.code}, ${said.message}');
    final loading = _loading;
    // It couldn't open what it was given. A podcast's file often sits behind
    // a chain of redirects through hosts that count downloads, and content
    // blockers refuse those hosts: once, the app asks where the chain ends
    // and hands the player that address instead.
    final asked = _asked;
    if (loading != null && asked != null && !_landed && said.code != web.MediaError.MEDIA_ERR_DECODE) {
      _landed = true;
      unawaited(_landing(asked).then((landing) {
        if (!identical(_loading, loading)) return;
        if (landing == null || landing == asked) {
          _loading = null;
          _to(SoundState.idle);
          return loading.completeError(failure);
        }
        _log.info('Playing from where its redirects end, ${landing.host}');
        _audio
          ..src = '$landing'
          ..playbackRate = _speed
          ..load();
      }));
      return;
    }
    _loading = null;
    _to(SoundState.idle);
    if (loading != null && !loading.isCompleted) {
      loading.completeError(failure);
    } else {
      _errors.add(failure);
    }
  }

  /// Plays; a browser that wants a press first leaves it paused.
  void _start() {
    unawaited(_audio.play().toDart.then<void>((_) {}, onError: (Object e) {
      if (!_wanted) return;
      _log.info('The browser didn’t start it: $e');
      _want(false);
    }));
  }

  void _interrupt() {
    final loading = _loading;
    _loading = null;
    if (loading != null && !loading.isCompleted) loading.completeError(const SoundException('interrupted'));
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
  Duration? get duration => _length;
  @override
  Duration get position => switch (_state) {
    SoundState.idle => Duration.zero,
    SoundState.loading => _from,
    _ => _duration(_audio.currentTime),
  };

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
  Future<void> load(Uri url, {required Duration from}) {
    _interrupt();
    final loading = _loading = Completer();
    _length = null;
    _buffered = Duration.zero;
    _from = from;
    _asked = url.isScheme('http') || url.isScheme('https') ? url : null;
    _landed = false;
    _to(SoundState.loading);
    _audio
      ..crossOrigin = crossOriginOf(url)
      ..src = '$url'
      ..playbackRate = _speed
      ..load();
    return loading.future;
  }

  @override
  Future<void> play() async {
    if (_wanted) return;
    _want(true);
    if (_state != SoundState.idle && _loading == null) _start();
  }

  @override
  Future<void> pause() async {
    if (!_wanted) return;
    _want(false);
    _audio.pause();
  }

  @override
  Future<void> stop() async {
    _interrupt();
    _to(SoundState.idle);
    _audio
      ..pause()
      ..removeAttribute('src')
      ..load();
    _length = null;
    _buffered = Duration.zero;
  }

  @override
  Future<void> seek(Duration position) async {
    if (_state == SoundState.idle) return;
    if (_loading != null) {
      _from = position;
      return;
    }
    _audio.currentTime = position.inMicroseconds / Duration.microsecondsPerSecond;
    _positions.add(position);
    _changed();
  }

  @override
  Future<void> setSpeed(double speed) async {
    _speed = speed;
    _audio.playbackRate = speed;
    _changed();
  }

  @override
  Future<void> setVolume(double volume) async => _audio.volume = volume.clamp(0, 1);

  @override
  Future<void> setMuted(bool muted) async => _audio.muted = muted;

  @override
  Future<void> wake() async {}

  @override
  Future<void> dispose() async {
    await stop();
    for (final c in [_changes, _playing, _states, _durations, _positions, _buffers, _errors]) {
      await c.close();
    }
  }
}
