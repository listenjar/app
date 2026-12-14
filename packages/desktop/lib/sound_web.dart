// The sound in a browser: the browser's own player, one `<audio>` element for
// the tab's life, with no picture. It fetches what it plays by itself, so a
// publisher's server needn't allow this page's origin.
import 'dart:async';
import 'dart:io';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'log.dart';
import 'playback_diagnostics.dart';
import 'playback_diagnostics_web.dart' as web_diag;
import 'sound.dart';
import 'web/media.dart';
import 'web/stream_host.dart' show streamHostDiagnostics;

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
    playbackAudioSnapshot = _diagnostics;
    playbackStreamSnapshot ??= streamHostDiagnostics;
    _audio
      ..preload = 'auto'
      // Speed changes the pace, not the voice.
      ..preservesPitch = true;
    void on(String event, void Function() heard) => _audio.addEventListener(event, ((web.Event _) => heard()).toJS);
    on('loadedmetadata', _opened);
    on('durationchange', _durationChanged);
    on('progress', _fetched);
    on('timeupdate', () => _positions.add(position));
    on('waiting', () {
      _recordAudio('waiting');
      _settle(waiting: true);
    });
    on('stalled', () => _recordAudio('stalled'));
    on('suspend', () => _recordAudio('suspend'));
    on('abort', () => _recordAudio('abort'));
    on('emptied', () => recordPlaybackEvent('sound.emptied'));
    on('seeking', () {
      _resetWatchdog();
      _recordAudio('seeking');
      _settle(waiting: true);
    });
    on('canplay', () => _settle(waiting: false));
    on('playing', () {
      _pausedSince = null;
      _recordAudio('playing');
      _settle(waiting: false);
    });
    on('seeked', () {
      _resetWatchdog();
      _recordAudio('seeked');
      _settle(waiting: _audio.readyState < 3);
    });
    on('ended', _ended);
    on('error', _failed);
    // The browser's own controls, a headset's button or another tab's sound
    // paused or played it.
    on('pause', () {
      _recordAudio('pause');
      _resetWatchdog();
      if (_wanted && !_audio.ended && _state != SoundState.loading) _want(false);
    });
    on('play', () {
      _recordAudio('play');
      _resetWatchdog();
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

  /// Diagnostic and watchdog state.
  String? _sourceKind;
  DateTime? _loadStartedAt;
  int? _lastErrorCode;
  String? _lastErrorMessage;
  String? _lastPlayError;
  Timer? _healthTimer;
  bool _monitoring = false;
  int? _lastDecoded;
  DateTime? _silentSince;
  double _silentStartPos = 0;
  bool _reportedSilent = false;
  double? _lastPos;
  DateTime? _stuckSince;
  DateTime? _pausedSince;
  bool _reportedStalled = false;

  void _recordAudio(String event) {
    final at = _audio.currentTime;
    final ahead = web_diag.bufferedAheadSeconds(_audio);
    recordPlaybackEvent(
      'sound.$event at=${at.isFinite ? at.toStringAsFixed(1) : '?'}s '
      'rs=${_audio.readyState} ns=${_audio.networkState} ahead=${ahead.toStringAsFixed(1)}s',
    );
  }

  Map<String, Object?> _diagnostics() {
    final error = _audio.error;
    final decoded = web_diag.decodedAudioBytes(_audio);
    final tracks = web_diag.enabledAudioTracks(_audio);
    return {
      'state': _state.name,
      'wanted': _wanted,
      'paused': _audio.paused,
      'ended': _audio.ended,
      'seeking': _audio.seeking,
      'muted': _audio.muted,
      'volume': roundSeconds(_audio.volume),
      'playbackRate': roundSeconds(_audio.playbackRate),
      'readyState': _audio.readyState,
      'networkState': _audio.networkState,
      'currentTime': roundSeconds(_audio.currentTime),
      if (_audio.duration.isFinite && _audio.duration > 0) 'duration': roundSeconds(_audio.duration),
      'buffered': web_diag.bufferedRanges(_audio),
      'bufferedAhead': roundSeconds(web_diag.bufferedAheadSeconds(_audio)),
      'decodedBytes': ?decoded,
      'enabledAudioTracks': ?tracks,
      if (_sourceKind != null) 'sourceKind': _sourceKind,
      if (error != null) 'errorCode': error.code else if (_lastErrorCode != null) 'errorCode': _lastErrorCode,
      if (error != null && error.message.isNotEmpty)
        'errorMessage': error.message
      else if (_lastErrorMessage != null && _lastErrorMessage!.isNotEmpty)
        'errorMessage': _lastErrorMessage,
      if (_lastPlayError != null) 'lastPlayError': _lastPlayError,
    };
  }

  void _resetWatchdog({bool clearReported = false}) {
    _lastDecoded = null;
    _silentSince = null;
    _silentStartPos = 0;
    _lastPos = null;
    _stuckSince = null;
    _pausedSince = null;
    if (clearReported) {
      _reportedSilent = false;
      _reportedStalled = false;
    }
  }

  void _startHealthWatch() {
    if (!_monitoring) {
      _monitoring = true;
      beginPlaybackMonitoring();
    }
    _healthTimer ??= Timer.periodic(const Duration(seconds: 1), (_) => _checkHealth());
  }

  void _stopHealthWatch() {
    _healthTimer?.cancel();
    _healthTimer = null;
    if (_monitoring) {
      _monitoring = false;
      endPlaybackMonitoring();
    }
    _resetWatchdog(clearReported: true);
  }

  void _checkHealth() {
    final now = DateTime.now();
    if (_loading != null && _state == SoundState.loading) {
      if (!_reportedStalled &&
          isBrowserOnline &&
          _loadStartedAt != null &&
          now.difference(_loadStartedAt!) >= const Duration(seconds: 20)) {
        _reportedStalled = true;
        final waited = now.difference(_loadStartedAt!).inMilliseconds;
        recordPlaybackEvent('watchdog.load_hung ${waited}ms');
        _log.warning(
          'Audio load hung',
          PlaybackHang(
            'PlaybackStalled',
            'Audio load hung before metadata',
            reason: 'audio_load_hung',
            context: capturePlaybackContext(reason: 'audio_load_hung', audioExtra: {'loadingForMs': waited}),
          ),
        );
      }
      return;
    }
    if (!_wanted || _state == SoundState.idle || _state == SoundState.completed || _audio.ended) {
      _resetWatchdog();
      return;
    }
    if (_audio.paused) {
      _silentSince = null;
      _stuckSince = null;
      _pausedSince ??= now;
      final pausedFor = now.difference(_pausedSince!);
      if (!_reportedStalled && pausedFor >= const Duration(seconds: 6)) {
        _reportedStalled = true;
        recordPlaybackEvent('watchdog.paused_unexpectedly ${pausedFor.inSeconds}s');
        _log.warning(
          'Audio paused unexpectedly',
          PlaybackHang(
            'PlaybackStalled',
            'Audio element paused while playback active',
            reason: 'audio_paused_unexpectedly',
            context: capturePlaybackContext(
              reason: 'audio_paused_unexpectedly',
              audioExtra: {'pausedForMs': pausedFor.inMilliseconds},
            ),
          ),
        );
      }
      return;
    }
    _pausedSince = null;
    if (_audio.seeking) {
      _silentSince = null;
      _stuckSince = null;
      return;
    }
    final pos = _audio.currentTime;
    if (!pos.isFinite) return;

    // Detect playback silent while the timer ticks: currentTime advances over
    // several seconds while the browser decodes zero new audio bytes.
    if (_state == SoundState.ready && !_audio.muted && _audio.volume > 0) {
      final decoded = web_diag.decodedAudioBytes(_audio);
      if (decoded != null) {
        if (_lastDecoded != null && decoded > _lastDecoded!) {
          _lastDecoded = decoded;
          _silentSince = null;
          _reportedSilent = false;
        } else if (_silentSince == null) {
          _lastDecoded = decoded;
          _silentSince = now;
          _silentStartPos = pos;
        } else {
          final wall = now.difference(_silentSince!);
          final mediaDelta = pos - _silentStartPos;
          final nearEnd = _audio.duration.isFinite && _audio.duration > 0 && pos >= _audio.duration - 2.0;
          if (!_reportedSilent &&
              wall >= const Duration(seconds: 6) &&
              mediaDelta >= 3.5 &&
              (decoded == 0 || !nearEnd)) {
            _reportedSilent = true;
            recordPlaybackEvent(
              'watchdog.silent dt=${mediaDelta.toStringAsFixed(1)}s wall=${wall.inSeconds}s decoded=${decoded ~/ 1024}k',
            );
            _log.warning(
              'Playback silent while timer advances',
              PlaybackHang(
                'PlaybackSilent',
                'Timer advancing with no decoded audio',
                reason: 'audio_silent_while_advancing',
                context: capturePlaybackContext(
                  reason: 'audio_silent_while_advancing',
                  audioExtra: {
                    'currentTimeDelta': roundSeconds(mediaDelta),
                    'decodedBytesDelta': 0,
                    'silentForMs': wall.inMilliseconds,
                  },
                ),
              ),
            );
          }
        }
      }
    } else {
      _silentSince = null;
    }

    // Detect playback cutting off / stalling without firing an element error.
    if (_lastPos == null) {
      _lastPos = pos;
      _stuckSince = now;
      return;
    }
    if ((pos - _lastPos!).abs() >= 0.05) {
      _lastPos = pos;
      _stuckSince = null;
      _reportedStalled = false;
      return;
    }
    _stuckSince ??= now;
    final stuck = now.difference(_stuckSince!);
    final ready = _audio.readyState >= 3;
    if (!_reportedStalled &&
        ((ready && stuck >= const Duration(seconds: 6)) ||
            (!ready && isBrowserOnline && stuck >= const Duration(seconds: 12)))) {
      _reportedStalled = true;
      final reason = ready ? 'audio_clock_frozen_while_ready' : 'audio_buffering_stalled';
      final message = ready ? 'Audio clock stopped advancing while ready' : 'Audio stalled waiting for data';
      recordPlaybackEvent('watchdog.$reason ${stuck.inSeconds}s rs=${_audio.readyState}');
      _log.warning(
        message,
        PlaybackHang(
          'PlaybackStalled',
          message,
          reason: reason,
          context: capturePlaybackContext(reason: reason, audioExtra: {'stalledForMs': stuck.inMilliseconds}),
        ),
      );
    }
  }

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
    _loadStartedAt = null;
    _resetWatchdog(clearReported: true);
    if (_from > Duration.zero) _audio.currentTime = _from.inMicroseconds / Duration.microsecondsPerSecond;
    _durationChanged();
    recordPlaybackEvent(
      'sound.loadedmetadata dur=${_audio.duration.isFinite ? _audio.duration.toStringAsFixed(1) : '?'}s '
      'rs=${_audio.readyState} ns=${_audio.networkState}',
    );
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
    _recordAudio('ended');
    _resetWatchdog();
    _to(SoundState.completed);
  }

  void _failed() {
    final said = _audio.error;
    // An emptied element says so too.
    if (said == null || _state == SoundState.idle) return;
    _lastErrorCode = said.code;
    _lastErrorMessage = said.message;
    recordPlaybackEvent('sound.error code=${said.code} ${said.message}');
    final failure = SoundException(
      said.message.isEmpty ? 'The browser couldn’t play this' : said.message,
      transient: said.code == web.MediaError.MEDIA_ERR_NETWORK,
    );
    _log.info('The browser gave up: code ${said.code}, ${said.message}');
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
          _loadStartedAt = null;
          _to(SoundState.idle);
          return loading.completeError(failure);
        }
        recordPlaybackEvent('sound.redirect_retry');
        _log.info('Playing from where its redirects end, ${landing.host}');
        _audio
          ..src = '$landing'
          ..playbackRate = _speed
          ..load();
      }));
      return;
    }
    _loading = null;
    _loadStartedAt = null;
    _to(SoundState.idle);
    if (loading != null && !loading.isCompleted) {
      loading.completeError(failure);
    } else {
      _errors.add(failure);
    }
  }

  /// Plays; a browser that wants a press first leaves it paused.
  void _start() {
    unawaited(_audio.play().toDart.then<void>((_) {
      _lastPlayError = null;
    }, onError: (Object e) {
      if (!_wanted) return;
      _lastPlayError = '$e';
      recordPlaybackEvent('sound.play_rejected $e');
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
    _sourceKind = sourceKindOf(url);
    _loadStartedAt = DateTime.now();
    _lastErrorCode = null;
    _lastErrorMessage = null;
    _lastPlayError = null;
    _resetWatchdog(clearReported: true);
    _startHealthWatch();
    recordPlaybackEvent('sound.load ${_sourceKind ?? 'other'} from=${(from.inMilliseconds / 1000).toStringAsFixed(1)}s');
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
    _resetWatchdog();
    if (_state != SoundState.idle && _loading == null) {
      _startHealthWatch();
      _start();
    }
  }

  @override
  Future<void> pause() async {
    if (!_wanted) return;
    _want(false);
    _resetWatchdog();
    _audio.pause();
  }

  @override
  Future<void> stop() async {
    _interrupt();
    _stopHealthWatch();
    if (_wanted) _want(false);
    _loadStartedAt = null;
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
    _resetWatchdog();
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
    if (identical(playbackAudioSnapshot, _diagnostics)) playbackAudioSnapshot = null;
    await stop();
    for (final c in [_changes, _playing, _states, _durations, _positions, _buffers, _errors]) {
      await c.close();
    }
  }
}
