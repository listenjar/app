// Watching: keeps the picture of the episode playing in step with its sound,
// as sharp as the window and the network allow, and only while someone can
// see it: closed, minimized, locked or on the Audio tab, there is no picture,
// and nothing of it is fetched or decoded. The picture follows the sound,
// which never waits for it but where the listener jumps: there both go to the
// same moment at once and move on together ([Watch._jump]). Widgets that show
// it are in watch_view.dart.
import 'dart:async';
import 'dart:math';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import 'library.dart';
import 'log.dart';
import 'os.dart';
import 'picture.dart';
import 'playback_diagnostics.dart';
import 'player.dart';
import 'transfer.dart' show network;
import 'video.dart';
import 'human_check.dart';
import 'youtube.dart';

final _log = Logger('watch');

const _tick = Duration(milliseconds: 100);

/// How long the sound waits for the picture where the listener jumps. Most take
/// a fifth of this; one the network is slower to bring meets the sound later.
const _patience = Duration(milliseconds: 1500);

/// How far behind the sound a picture may come in, in seconds: it runs a
/// little faster until it has caught up, which nobody notices, where another
/// seek would hold it still.
const _late = 0.6;

/// How long a seek within what's fetched already takes, at most, in seconds.
const _hop = 0.3;

/// How far behind the sound, in seconds, a picture may be for it to wait for
/// what's between them to be fetched, and how long: with any more, starting
/// afresh a little ahead of the sound is sooner.
const _reach = 8.0;
const _lagging = Duration(seconds: 3);

/// How long after the last viewer goes its picture stays, for the next: Now
/// Playing closing into the mini player.
const _linger = Duration(milliseconds: 800);

/// The buffer a sharper picture needs, and how long it must have lasted; and
/// the buffer below which a lesser one is chosen, if the network is why.
const _plenty = Duration(seconds: 15);
const _steady = Duration(seconds: 10);
const _scarce = Duration(seconds: 4);

/// How long one that was too much for the network isn't tried again.
const _retrying = Duration(minutes: 2);

/// What even the mini player gets, if the network does: it's one click from
/// being large, and less hardly saves anything.
const _floor = 360.0;

/// Until the network has been measured.
const _unmeasured = 720;

/// Sharper than this needs a decoder in the hardware.
const _softwareLines = 1080;

/// How a picture goes with the sound ([_Shown.pace]).
sealed class _Pace {
  const _Pace();
}

/// Still, at a frame: the sound is paused, or gets there in [lead] seconds.
final class _Stands extends _Pace {
  const _Stands({this.lead = 0, this.misses = 0, this.sent});
  final double lead;

  /// When it was sent there, if it was.
  final DateTime? sent;

  /// Seeks in a row that came in too late for a sound that played on.
  final int misses;
}

/// On its way to where it was sent, [lead] seconds ahead of the sound.
final class _Seeks extends _Pace {
  _Seeks({this.lead = 0, this.misses = 0, this.landing});
  final since = DateTime.now();
  final double lead;
  final int misses;

  /// What the sound waits for, where the listener jumped.
  final Completer<void>? landing;
}

/// Still, behind a sound that plays on: once what's between them is fetched,
/// it hops to the sound.
final class _Lags extends _Pace {
  _Lags(this.misses);
  final since = DateTime.now();
  final int misses;
}

/// Playing, as the sound does, from where it was [sent], if it was.
final class _Runs extends _Pace {
  const _Runs(this.sent);
  final DateTime? sent;
}

/// A picture and how it follows.
final class _Shown {
  _Shown(this.rendition, this.picture);
  final Rendition rendition;
  final Picture picture;
  final token = CancellationToken();

  /// What it plays, once that's known.
  Uri? url;
  _Pace _pace = const _Stands();
  double speed = 0;

  /// How long a seek takes here, in seconds, as the last ones did: how far
  /// ahead of a sound that plays on it's sought ([Watch._follow]).
  double seekTime = kIsWeb ? 0.8 : 0.25;
  DateTime? startedAt;
  final since = DateTime.now();

  _Pace get pace => _pace;

  /// Whatever it does next, a sound that waited for its seek goes on.
  set pace(_Pace next) {
    final before = _pace;
    _pace = next;
    if (before case _Seeks(:final landing?)) landing.complete();
  }

  bool get running => _pace is _Runs;
  int get misses => switch (_pace) {
    _Stands(:final misses) || _Seeks(:final misses) || _Lags(:final misses) => misses,
    _Runs() => 0,
  };

  /// Pauses it at the frame it's at, to meet the sound there or go elsewhere.
  void stand() {
    if (running) unawaited(picture.pause());
    pace = const _Stands();
  }

  void seek(Duration to, _Seeks pace) {
    this.pace = pace;
    unawaited(picture.seek(to));
  }

  Future<void> dispose() {
    token.cancel();
    pace = const _Stands();
    return picture.dispose();
  }
}

final class Watch extends ChangeNotifier with WidgetsBindingObserver {
  Watch(this._player, this._library) {
    WidgetsBinding.instance.addObserver(this);
    _player.addListener(_update);
    _player.alongside = _jump;
    _library.addListener(_update);
    if (kIsWeb) playbackVideoSnapshot = _videoDiagnostics;
  }

  final Player _player;
  final Library _library;

  /// What draws a picture; in UI tests, nothing does.
  static Picture Function() makePicture = openPicture;

  /// Whether the app's window is on screen, as far as the system says
  /// (tray.dart): a computer's says hidden of one that's merely covered.
  bool Function() windowOpen = () => true;

  final _viewers = <Object, Size>{};
  Timer? _timer;
  Timer? _leaving;
  Timer? _shrinking;
  Timer? _growing;

  /// The load's source that [_renditions] are of.
  Source? _source;
  Future<void>? _finding;
  List<Rendition> _renditions = const [];
  _Shown? _current;
  _Shown? _incoming;
  Object? _failure;
  int _failures = 0;
  DateTime? _retryAt;

  /// Web video freeze watchdog state.
  _Shown? _watchedShown;
  int? _lastVideoFrames;
  DateTime? _videoFreezeSince;
  double _videoFreezeAudioStart = 0;
  String? _videoStuckReason;
  DateTime? _videoStuckSince;
  int _videoStuckFrames = 0;
  double _videoStuckAudioStart = 0;
  bool _reportedVideoFreeze = false;

  void _resetVideoWatch({bool clearReported = false}) {
    _lastVideoFrames = null;
    _videoFreezeSince = null;
    _videoFreezeAudioStart = 0;
    _videoStuckReason = null;
    _videoStuckSince = null;
    _videoStuckAudioStart = 0;
    if (clearReported) {
      _watchedShown = null;
      _reportedVideoFreeze = false;
    }
  }

  Map<String, Object?> _videoDiagnostics() {
    final s = _current;
    final p = s?.picture;
    return {
      'offered': offered,
      'opened': opened,
      'on': _on,
      'visible': _visible,
      'viewers': _viewers.length,
      'failures': _failures,
      if (s != null) ...{
        'running': s.running,
        'seeks': s.misses,
        'quality': s.rendition.name,
        if (s.rendition.codec != null) 'codec': s.rendition.codec!.name,
        if (s.rendition.bitrate > 0) 'bitrate': s.rendition.bitrate,
        'behindMs': (_player.position - p!.position).inMilliseconds,
        ...?p.diagnostics,
      },
      if (_incoming != null) 'hasIncoming': true,
    };
  }

  /// The lines asked for in the quality menu, until the app closes; null for
  /// as many as fit.
  int? get pinned => _pinned;
  int? _pinned;

  /// Bits a second the network gives; null until measured.
  double? get _measured => (_renditions.firstOrNull?.metered ?? false) ? network.bitsPerSecond : _seenSpeed;

  /// What libmpv says of one it fetches itself.
  double? _seenSpeed;

  /// Until when nothing sharper is tried, the network having given too little.
  DateTime? _notTill;

  /// Since when there has been room for a sharper picture.
  DateTime? _plentySince;
  DateTime? _changedAt;

  /// Decoded in software here, as a picture that played said, or as known of
  /// libmpv on this platform.
  static final _software = <PictureCodec>{if (appleDecoders) ...{PictureCodec.vp9, PictureCodec.av1}};

  /// Once Now Playing has shown a picture, the mini player does too, until
  /// playback stops.
  bool get opened => _opened;
  bool _opened = false;

  /// The episode loaded has a picture to show, on the tab it's on.
  bool get offered => switch (_player.current) {
    final e? => _player.canWatch(e) && _player.watches(e) && (_player.source == null || _player.source!.pictures != null),
    null => false,
  };

  /// Its frame to show, if there is one yet.
  Picture? get picture => switch (_current?.picture) {
    final p? when p.ready => p,
    _ => null,
  };

  /// Why the picture failed, while it did.
  Object? get failure => _failure;

  bool get _fromYouTube => _player.current?.pictureVideoId != null;

  /// Whether [failure] is a browser YouTube failure that the installed app avoids.
  bool get failureWantsApp => wantsApp(_failure, youtube: _fromYouTube);

  /// The picture's shape.
  double get aspect {
    final size = _current?.picture.size;
    if (size != null && size.height > 0) return size.width / size.height;
    final r = _renditions.where((r) => r.height > 0 && r.width > 0).firstOrNull;
    return r == null ? 16 / 9 : r.width / r.height;
  }

  /// Why there's no picture, as the listener reads it.
  String? get problem => _failure == null || !offered ? null : switch (_failure) {
    VideoUnavailable(:final reason) => '$reason. The sound plays on.',
    final failure when notAPerson(failure) => notConfirmed,
    final failure when wantsApp(failure, youtube: _fromYouTube) => browserYouTubeNote(failure),
    final failure when wantsYouTube(failure) => '${youTubeSignInNote(failure)} The sound plays on.',
    SignInRequired() => 'YouTube wants to confirm you’re not a bot before it shows this. The sound plays on.',
    StateError(:final message) => '$message. The sound plays on.',
    _ => 'Couldn’t load the video. The sound plays on.',
  };

  /// The picture on screen now.
  Rendition? get rendition => _current?.rendition;

  /// The choices of sharpness, sharpest first: one of each.
  List<Rendition> get choices {
    final byName = <String, Rendition>{};
    for (final r in _renditions) {
      final had = byName[r.name];
      if (had == null || _rank(r) < _rank(had)) byName[r.name] = r;
    }
    return [...byName.values]..sort((a, b) => b.lines.compareTo(a.lines));
  }

  /// Easier to decode comes first, unless quicker to start partway here
  /// (picture.dart's codecOrder).
  static int _rank(Rendition r) => switch (r.codec) {
    null => 0,
    final c when _software.contains(c) => 10 + codecOrder.indexOf(c),
    final c => codecOrder.indexOf(c),
  };

  /// What it's doing, for `ext.listenjar.state`.
  Map<String, Object?> get state {
    Map<String, Object?>? of(_Shown? s) => s == null ? null : {
      'quality': s.rendition.name,
      'codec': s.rendition.codec?.name,
      'bitrate': s.rendition.bitrate,
      'size': s.picture.size?.toString(),
      'ready': s.picture.ready,
      'loaded': s.picture.loaded,
      'seeking': s.picture.seeking,
      'seeks': s.misses,
      'running': s.running,
      'behindMs': (_player.position - s.picture.position).inMilliseconds,
      'ahead': '${s.picture.ahead}',
      'hardware': s.picture.hardware,
      'dropped': s.picture.dropped,
    };
    return {
      'offered': offered,
      'opened': opened,
      'on': _on,
      'visible': _visible,
      'viewers': [for (final v in _viewers.values) '$v'],
      'choices': [for (final c in choices) '${c.name} ${c.codec?.name ?? ''}'.trim()],
      'pinned': pinned,
      'measured': _measured?.round(),
      'current': of(_current),
      'incoming': of(_incoming),
      'problem': problem,
    };
  }

  void pin(int? lines) {
    _pinned = lines;
    _failure = null;
    _failures = 0;
    _retryAt = null;
    notifyListeners();
    _choose();
  }

  /// Tries again for a picture that failed.
  void retry() {
    _failure = null;
    _failures = 0;
    _retryAt = null;
    _source = null;
    _update();
  }

  /// [viewer] shows the picture, at [pixels] of the screen.
  void show(Object viewer, Size pixels, {bool opens = true}) {
    if (opens) _opened = true;
    if (_viewers[viewer] == pixels) return;
    final had = _want;
    _viewers[viewer] = pixels;
    _leaving?.cancel();
    _leaving = null;
    if (_want < had) {
      _shrunk();
    } else {
      _shrinking?.cancel();
      _shrinking = null;
      // Larger: sharper at once, or once a window stops being dragged.
      if (_want > had && _current != null) {
        _growing?.cancel();
        _growing = Timer(const Duration(milliseconds: 300), _choose);
      }
    }
    _update();
  }

  /// The mini player's, perhaps only for a moment.
  void _shrunk() => _shrinking ??= Timer(_steady, () {
    _shrinking = null;
    _choose();
  });

  void hide(Object viewer) {
    final had = _want;
    if (_viewers.remove(viewer) == null) return;
    if (_viewers.isNotEmpty) {
      if (_want < had) _shrunk();
      return;
    }
    _leaving ??= Timer(_linger, () {
      _leaving = null;
      _update();
    });
  }

  /// The lines of the largest viewer, in pixels.
  double get _want => _viewers.values.fold(0.0, (most, s) => max(most, min(s.width, s.height)));

  bool get _seen => _visible && (_viewers.isNotEmpty || _leaving != null);
  bool get _on => offered && _seen && _player.source != null && _player.source!.pictures != null && _player.prepared;

  /// What the system last said of the window, or the app.
  AppLifecycleState _lifecycle = WidgetsBinding.instance.lifecycleState ?? AppLifecycleState.resumed;

  bool get _visible {
    final computer = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    return switch (_lifecycle) {
      AppLifecycleState.resumed => true,
      // iOS ends an app that draws in the background.
      AppLifecycleState.inactive => !Platform.isIOS,
      AppLifecycleState.hidden || AppLifecycleState.paused || AppLifecycleState.detached => computer && windowOpen(),
    };
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    if (state == AppLifecycleState.inactive && Platform.isIOS) {
      // A call, or the app switcher: it may be back at once.
      for (final s in [_current, _incoming]) {
        if (s != null && s.running) s.stand();
      }
      return;
    }
    // Back: the network may be another by now.
    if (state == AppLifecycleState.resumed && _failure != null) return retry();
    _update();
  }

  void _update() {
    final source = _player.source;
    if (_player.current == null) _opened = false;
    if (!identical(source, _source)) {
      _drop();
      _source = source;
      _renditions = const [];
      _finding = null;
      _failure = null;
      _failures = 0;
      _retryAt = null;
    }
    if (!_on) {
      _growing?.cancel();
      if (_current != null || _incoming != null) _drop();
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(_tick, (_) => _ticked());
      if (_failure != null || _retryAt != null) {
        // Until it's tried again.
      } else if (_renditions.isEmpty) {
        _finding ??= _find(source!);
      } else if (_current == null && _incoming == null) {
        _choose();
      }
      // Paused, or on again: with the sound, not at the next tick.
      if (_current case final s?) _follow(s);
    }
    notifyListeners();
  }

  Future<void> _find(Source source) async {
    try {
      final found = await traced(_log, 'pictures of ${source.id}', source.pictures!, describe: (r) => '${r.length}');
      if (!identical(source, _source)) return;
      if (found.isEmpty) throw StateError('This video has no picture that plays here');
      _renditions = found;
      _choose();
    } on CancelledException {
      // Another episode.
    } catch (e, stack) {
      if (!identical(source, _source)) return;
      _failed(e, stack);
      _finding = null;
    }
    notifyListeners();
  }

  void _failed(Object e, StackTrace stack) {
    _failures++;
    recordPlaybackEvent('watch.failed try=$_failures ${e.runtimeType}');
    _log.info('No picture (try $_failures)', e, stack);
    if (_failures >= 4) {
      _failure = e;
      _log.warning('No picture', e, stack);
      return;
    }
    // A file that's gone: there may be others.
    if (_renditions.any((r) => r.local)) {
      _renditions = const [];
      _finding = null;
    }
    _retryAt = DateTime.now().add(Duration(seconds: 1 << _failures));
  }

  /// The picture there should be, of a network that gives [measured].
  Rendition? _wanted(double? measured) {
    if (_renditions.isEmpty) return null;
    final choices = this.choices;
    if (_pinned case final lines?) {
      return choices.where((r) => r.lines <= lines).firstOrNull ?? choices.last;
    }
    // Only what the hardware decodes, or little enough that it needn't.
    bool easy(Rendition r) => r.lines <= _softwareLines ? r.codec != PictureCodec.av1 || !_software.contains(r.codec) : !_software.contains(r.codec);
    final usable = choices.where(easy).toList();
    if (usable.isEmpty) return choices.last;
    final want = max(_want, _floor) * 0.9;
    // Sharpest first: the last that's sharp enough.
    final fits = usable.where((r) => r.lines >= want).lastOrNull ?? usable.first;
    return usable.where((r) {
      if (r.lines > fits.lines) return false;
      if (r.local || r.bitrate == 0) return true;
      return measured == null ? r.lines <= max(_unmeasured, usable.last.lines) : r.bitrate <= measured * 0.8;
    }).firstOrNull ?? usable.last;
  }

  /// Loads the picture there should be, beside the one there is.
  void _choose() {
    if (!_on || _failure != null) return;
    final wanted = _wanted(_measured);
    final have = (_incoming ?? _current)?.rendition;
    if (wanted == null || identical(wanted, have)) return;
    if (identical(wanted, _current?.rendition)) {
      // Back to the one on screen.
      unawaited(_incoming?.dispose());
      _incoming = null;
      return;
    }
    unawaited(_incoming?.dispose());
    final shown = _Shown(wanted, makePicture());
    _changedAt = DateTime.now();
    _plentySince = null;
    if (_current == null) {
      _current = shown;
    } else {
      _incoming = shown;
    }
    shown.picture.changes.addListener(_pictureChanged);
    unawaited(_load(shown));
  }

  Duration _clampTarget(Duration to) {
    if (to < Duration.zero) return Duration.zero;
    final end = _player.duration;
    return end != null && to > end ? end : to;
  }

  Future<void> _load(_Shown shown) async {
    final running = _player.advancing;
    final at = _player.position;
    final leadMs = !running
      ? 0
      : (shown.rendition.local || at < const Duration(seconds: 2) ? 400 : 1500) * _player.speed ~/ 1;
    final from = _clampTarget(at + Duration(milliseconds: leadMs));
    shown.pace = _Stands(lead: (from - at).inMicroseconds / Duration.microsecondsPerSecond);
    try {
      final url = await shown.rendition.open(shown.token, from);
      if (shown.token.isCancelled) return;
      shown.url = url;
      _log.fine('Picture ${shown.rendition.name} ${shown.rendition.codec?.name ?? ''} from $from');
      await shown.picture.load(url, from: from);
      if (shown.token.isCancelled) return;
      _failures = 0;
    } catch (e, stack) {
      if (shown.token.isCancelled) return;
      if (identical(_incoming, shown)) _incoming = null;
      if (identical(_current, shown)) _current = null;
      unawaited(shown.dispose());
      _failed(e, stack);
    }
    notifyListeners();
  }

  /// The listener jumps [to] a moment: the picture goes there as the sound
  /// does, and the sound waits for it, up to [_patience].
  Future<void>? _jump(Duration to) {
    final current = _current;
    final landing = _on && current != null && current.picture.ready && _player.playing ? Completer<void>() : null;
    for (final s in [current, _incoming]) {
      if (s == null || !s.picture.loaded) continue;
      s.stand();
      if (s.url case final url?) _player.streams.jump(url, to);
      s.seek(_clampTarget(to), _Seeks(landing: identical(s, current) ? landing : null));
    }
    return landing?.future.timeout(_patience, onTimeout: () {});
  }

  void _pictureChanged() {
    final incoming = _incoming;
    if (incoming != null && incoming.picture.ready && !incoming.picture.seeking && (incoming.running || !_player.advancing)) {
      final old = _current;
      _current = incoming;
      _incoming = null;
      notifyListeners();
      // Once the new one is on screen.
      WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(old?.dispose()));
      WidgetsBinding.instance.scheduleFrame();
    } else {
      notifyListeners();
    }
    final current = _current;
    if (current == null) return;
    // There: the sound goes on now, and the picture as it does ([_update]).
    if (!current.picture.seeking) _follow(current);
    if (current.picture.hardware != false) return;
    final codec = current.rendition.codec;
    if (codec == null || current.rendition.lines <= _softwareLines || !_software.add(codec)) return;
    _log.info('${codec.name} is decoded in software here');
    _choose();
  }

  void _ticked() {
    if (_lifecycle == AppLifecycleState.inactive && Platform.isIOS) return;
    if (!_on) return _update();
    if (_retryAt case final at? when DateTime.now().isAfter(at)) {
      _retryAt = null;
      _update();
    }
    final (current, incoming) = (_current, _incoming);
    if (current != null) {
      if (_cutShort(current)) return;
      _follow(current);
      if (kIsWeb) _watchVideoHealth(current);
    } else if (kIsWeb) {
      _resetVideoWatch(clearReported: true);
    }
    if (incoming != null) {
      _follow(incoming);
      _pictureChangedIfReady(incoming);
    }
    if (current != null && incoming == null) _adapt(current);
  }

  /// Catches a frozen or stuck `<video>` on web while sound/timer advances.
  void _watchVideoHealth(_Shown s) {
    if (!identical(_watchedShown, s)) {
      _resetVideoWatch(clearReported: true);
      _watchedShown = s;
    }
    if (!isPageVisible || !_on || !_player.advancing || _viewers.isEmpty) {
      _resetVideoWatch();
      return;
    }
    final p = s.picture;
    if (!p.loaded) return;
    final now = DateTime.now();
    final audioSec = _player.position.inMicroseconds / Duration.microsecondsPerSecond;
    final duration = _player.duration;
    final nearEnd = duration != null && duration > Duration.zero && audioSec >= duration.inMicroseconds / Duration.microsecondsPerSecond - 2.0;

    // 1) Frozen on one frame while audio ticks.
    if (p.ready) {
      final frames = p.frames;
      if (_lastVideoFrames != null && frames > _lastVideoFrames!) {
        _lastVideoFrames = frames;
        _videoFreezeSince = null;
        _reportedVideoFreeze = false;
      } else if (_videoFreezeSince == null) {
        _lastVideoFrames = frames;
        _videoFreezeSince = now;
        _videoFreezeAudioStart = audioSec;
      } else {
        final wall = now.difference(_videoFreezeSince!);
        final audioDelta = audioSec - _videoFreezeAudioStart;
        if (!_reportedVideoFreeze &&
            !nearEnd &&
            wall >= const Duration(seconds: 8) &&
            audioDelta >= 4.0) {
          _reportedVideoFreeze = true;
          recordPlaybackEvent('watchdog.video_frozen dt=${audioDelta.toStringAsFixed(1)}s wall=${wall.inSeconds}s frames=$frames');
          _log.warning(
            'Video frozen on one frame while playback advances',
            PlaybackHang(
              'VideoFrozen',
              'Video frame frozen while playback advances',
              reason: 'video_frames_frozen',
              context: capturePlaybackContext(
                reason: 'video_frames_frozen',
                videoExtra: {
                  'audioDelta': roundSeconds(audioDelta),
                  'framesDelta': 0,
                  'frozenForMs': wall.inMilliseconds,
                },
              ),
            ),
          );
          return;
        }
      }
    }

    // 2) Seeking, desynced, detached, or paused while Watch expects video running.
    final diag = p.diagnostics;
    final behind = (_player.position - p.position).inMicroseconds / Duration.microsecondsPerSecond;
    final (String?, Duration, double) anomaly = switch (null) {
      // On a slow network it's only late, while the stream still comes.
      _ when p.seeking => ('video_seeking_stuck', streamFlows ? const Duration(seconds: 30) : const Duration(seconds: 10), 4.0),
      _ when p.ready && diag?['connected'] == false => ('video_detached', const Duration(seconds: 6), 3.0),
      _ when s.running && diag?['paused'] == true => ('video_paused_while_running', const Duration(seconds: 6), 3.0),
      _ when behind.abs() > 3.5 => ('video_desync_stuck', const Duration(seconds: 10), 4.0),
      _ => (null, Duration.zero, 0.0),
    };
    final (reason, minWall, minAudio) = anomaly;
    if (reason == null) {
      _videoStuckReason = null;
      _videoStuckSince = null;
      return;
    }
    // A frame shown since is one seek done, and another under way.
    if (_videoStuckReason != reason || _videoStuckSince == null || _videoStuckFrames != p.frames) {
      _videoStuckReason = reason;
      _videoStuckFrames = p.frames;
      _videoStuckSince = now;
      _videoStuckAudioStart = audioSec;
      return;
    }
    final wall = now.difference(_videoStuckSince!);
    final audioDelta = audioSec - _videoStuckAudioStart;
    if (!_reportedVideoFreeze && !nearEnd && wall >= minWall && audioDelta >= minAudio) {
      _reportedVideoFreeze = true;
      recordPlaybackEvent('watchdog.$reason dt=${audioDelta.toStringAsFixed(1)}s wall=${wall.inSeconds}s');
      _log.warning(
        'Video stuck while playback advances',
        PlaybackHang(
          'VideoFrozen',
          'Video stuck while playback advances',
          reason: reason,
          context: capturePlaybackContext(
            reason: reason,
            videoExtra: {
              'audioDelta': roundSeconds(audioDelta),
              'stuckForMs': wall.inMilliseconds,
            },
          ),
        ),
      );
    }
  }

  /// Drops [s] when it ended because the network brought no more of it: libmpv
  /// takes that for its end, and would show its last frame from then on.
  bool _cutShort(_Shown s) {
    if (!s.picture.loaded || !s.picture.ended) return false;
    final failure = s.picture.failure ?? switch (s.url) {
      final url? => _player.streams.failure(url),
      null => null,
    };
    if (failure == null) return false;
    _drop();
    _failed(failure, StackTrace.current);
    notifyListeners();
    return true;
  }

  void _pictureChangedIfReady(_Shown incoming) {
    if (incoming.picture.ready && incoming.running) _pictureChanged();
  }

  /// Keeps [s] in step with the sound. Where the listener jumps is [_jump]'s;
  /// this is for a picture that comes on partway, or that the network held
  /// up: the sound plays on, so it's sought a little ahead, to be there as
  /// the sound is.
  void _follow(_Shown s) {
    final p = s.picture;
    if (!p.loaded || p.seeking || (_lifecycle == AppLifecycleState.inactive && Platform.isIOS)) return;
    if (s.pace case _Seeks(:final since, :final lead, :final misses)) {
      final took = DateTime.now().difference(since).inMicroseconds / Duration.microsecondsPerSecond;
      s.seekTime = max(took, s.seekTime * 0.5).clamp(0.1, 8.0);
      s.pace = _Stands(lead: lead, misses: misses, sent: since);
    }
    final speed = _player.speed;
    final at = _player.position;
    final behind = (at - p.position).inMicroseconds / Duration.microsecondsPerSecond;

    /// Meets the sound [secs] from now.
    void meet(double secs, int misses) {
      final target = _clampTarget(at + Duration(milliseconds: (secs * speed * 1000).round()));
      if (misses % 3 == 0) {
        recordPlaybackEvent(
          'watch.meet to=${(target.inMilliseconds / 1000).toStringAsFixed(1)}s '
          'behind=${behind.toStringAsFixed(1)}s misses=$misses',
        );
      }
      s.seek(target, _Seeks(lead: (target - at).inMicroseconds / Duration.microsecondsPerSecond, misses: misses + 1));
    }

    /// Where it isn't fetched: further each time it comes in too late, so that
    /// a slow host's does.
    void seekAhead(int misses) => meet(((s.seekTime * 1.2 + 0.1) * (1 + misses * 0.5)).clamp(0.2, 10.0), misses);

    /// Whether it gets to the sound within what's fetched, and has set off.
    bool hop(int misses) {
      final secs = _hop * (1 + misses);
      if (behind + secs * speed > p.ahead.inMicroseconds / Duration.microsecondsPerSecond) return false;
      meet(secs, misses);
      return true;
    }

    /// Behind, with the sound playing on.
    void catchUp(int misses) {
      if (hop(misses)) return;
      // A file here is read as it's needed, wherever that is.
      if (behind > _reach || s.rendition.local) return seekAhead(misses);
      s.pace = _Lags(misses);
    }

    switch (s.pace) {
      case _Runs() when !_player.advancing:
        s.stand();
      // Paused, or waiting for the network: the frame there. Of a sound that
      // waits, one a little on does, which is where it was to meet it.
      case _Stands(:final lead, :final sent) when !_player.advancing:
        final off = _player.playing ? behind > 0.5 || behind < -max(2.0, lead + 1.0) : behind.abs() > 0.15;
        if (off && !(p.ended && behind > 0)) {
          s.seek(_clampTarget(at), _Seeks());
        } else {
          s.pace = _Stands(lead: lead, sent: sent);
        }
      case _Stands(:final misses) when p.ended:
        if (behind < -1) s.seek(_clampTarget(at), _Seeks(misses: misses));
      // Waiting, at a frame a little on, for the sound to get there.
      case _Stands(:final lead, :final misses, :final sent):
        if (behind < -max(2.0, lead + 1.0)) {
          seekAhead(misses);
        } else if (behind > (_late + misses * 0.4) * max(1.0, speed)) {
          catchUp(misses);
        } else if (behind >= -0.02) {
          s.pace = _Runs(sent);
          s.startedAt ??= DateTime.now();
          _syncSpeed(s, behind);
          unawaited(p.play());
        }
      case _Lags() when !_player.advancing || p.ended || behind <= _late:
        s.pace = const _Stands();
      case _Lags(:final since, :final misses):
        if (!hop(misses) && (behind > _reach || DateTime.now().difference(since) > _lagging)) seekAhead(misses);
      case _Runs() when p.ended:
        if (behind < -1) {
          s.stand();
          s.seek(_clampTarget(at), _Seeks());
        }
      // Ahead, as the sound paused to buffer: the sound catches up if it's
      // close.
      case _Runs() when behind < -0.7:
        s.stand();
        if (behind <= -4.0) seekAhead(0);
      // Out of data.
      case _Runs(:final sent) when behind > 3.5 || (behind > 1.5 && p.ahead == Duration.zero):
        if (sent != null && DateTime.now().difference(sent) < const Duration(seconds: 1) && behind <= 4.0) return;
        s.stand();
        catchUp(0);
      case _Runs():
        _syncSpeed(s, behind);
      case _Seeks():
        break;
    }
  }

  void _syncSpeed(_Shown s, double behind) {
    final base = _player.speed;
    final nudging = (s.speed - base).abs() > 0.005;
    // Hysteresis deadband: stays silent at 1x within lip-sync tolerance
    // instead of oscillating on every frame.
    if (behind.abs() <= (nudging ? 0.015 : 0.035)) {
      _speed(s, base);
      return;
    }
    _speed(s, base * (1 + (behind * 0.8).clamp(-0.15, 0.4)));
  }

  void _speed(_Shown s, double speed) {
    if ((s.speed - speed).abs() < 0.005) return;
    s.speed = speed;
    unawaited(s.picture.setSpeed(speed));
  }

  /// Less sharp before it would stall, and sharper once there's room.
  void _adapt(_Shown s) {
    final p = s.picture;
    if (!p.loaded || _pinned != null || s.rendition.local || _renditions.length < 2) return;
    if (p.fetching case final bytes? when bytes > 0 && DateTime.now().difference(s.since) > const Duration(seconds: 1)) {
      final bits = bytes * 8;
      _seenSpeed = _seenSpeed == null ? bits : _seenSpeed! * 0.97 + bits * 0.03;
    }
    final now = DateTime.now();
    if (_changedAt != null && now.difference(_changedAt!) < const Duration(seconds: 5)) return;
    final need = s.rendition.bitrate * _player.speed;
    final runningEnough = s.running && !p.seeking && s.startedAt != null && now.difference(s.startedAt!) >= const Duration(seconds: 5);
    final stuckLoading = !s.running && now.difference(s.since) >= const Duration(seconds: 12);
    if ((runningEnough || stuckLoading) && p.ahead < _scarce && (p.fetching != null || stuckLoading) && (_measured ?? 0) < need * 1.1) {
      _notTill = now.add(_retrying);
      final wanted = _wanted(_measured);
      if (wanted != null && wanted.lines < s.rendition.lines) {
        _log.info('${s.rendition.name} is more than the network’s ${((_measured ?? 0) / 1e6).toStringAsFixed(1)} Mbit/s; to ${wanted.name}');
        _choose();
      }
      return;
    }
    // What libmpv fetches itself comes as it's needed once there's plenty, so
    // its speed says little of what the network could give: tried a step at
    // a time.
    if (!s.rendition.metered && p.ahead >= _plenty && (_notTill == null || now.isAfter(_notTill!))) {
      final best = _wanted(double.infinity)?.lines ?? 0;
      final next = choices.where((r) => r.lines > s.rendition.lines && r.lines <= best).lastOrNull;
      if (next != null) _seenSpeed = max(_seenSpeed ?? 0, next.bitrate * _player.speed * 1.6);
    }
    final wanted = _wanted(_measured);
    if (p.ahead < (p.fetching == null ? Duration.zero : _plenty) || wanted == null || wanted.lines <= s.rendition.lines || (_measured ?? 0) < wanted.bitrate * _player.speed * 1.5) {
      _plentySince = null;
      return;
    }
    if (now.difference(_plentySince ??= now) > _steady) _choose();
  }

  void _drop() {
    for (final s in [_current, _incoming]) {
      unawaited(s?.dispose());
    }
    _current = _incoming = null;
    _resetVideoWatch(clearReported: true);
  }

  @override
  void dispose() {
    if (identical(playbackVideoSnapshot, _videoDiagnostics)) playbackVideoSnapshot = null;
    WidgetsBinding.instance.removeObserver(this);
    _player.removeListener(_update);
    if (_player.alongside == _jump) _player.alongside = (_) => null;
    _library.removeListener(_update);
    _timer?.cancel();
    _leaving?.cancel();
    _shrinking?.cancel();
    _growing?.cancel();
    _drop();
    super.dispose();
  }
}
