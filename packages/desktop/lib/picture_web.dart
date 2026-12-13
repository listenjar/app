// The picture in a browser: the browser's own player, a muted `<video>`
// element in the page under Flutter's canvas, one to a picture. It fetches
// what it plays by itself: a podcast's file from its host, a download from
// the browser's files (a blob), and a YouTube picture from this page's
// service worker (web/stream_host.dart), in ranges, as libmpv does over
// loopback. YouTube's files are fragments with an index up front (DASH),
// which a browser plays and seeks from a plain address, so nothing here feeds
// the player by hand.
import 'dart:async';
import 'dart:js_interop';

import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

import 'log.dart';
import 'picture.dart';
import 'playback_diagnostics.dart';
import 'playback_diagnostics_web.dart' as web_diag;
import 'sound.dart' show SoundException;
import 'web/media.dart';
import 'youtube.dart' show PictureCodec;

final _log = Logger('picture');

final class _Changes extends ChangeNotifier {
  void changed() => notifyListeners();
}

Duration _duration(num seconds) => Duration(microseconds: (seconds * Duration.microsecondsPerSecond).round());

final class _BrowserPicture implements Picture {
  _BrowserPicture() {
    _video
      // The sound has a player of its own.
      ..muted = true
      ..preload = 'auto'
      // A phone's browser would take the whole screen for it otherwise.
      ..playsInline = true
      ..disablePictureInPicture = true
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.objectFit = 'contain'
      ..style.display = 'block'
      // Clicks are the app's: it's drawn under Flutter's own widgets.
      ..style.pointerEvents = 'none';
    void on(String event, void Function() heard) => _video.addEventListener(event, ((web.Event _) {
      if (!_disposed) heard();
    }).toJS);
    on('loadedmetadata', _opened);
    on('loadeddata', _framed);
    on('resize', _sized);
    on('error', _failed);
    for (final event in const ['waiting', 'stalled', 'suspend', 'abort', 'ended']) {
      on(event, () {
        _recordVideo(event);
        _changed();
      });
    }
    for (final event in const ['seeking', 'seeked', 'playing', 'progress']) {
      on(event, _changed);
    }
    _cancelFrames = web_diag.watchVideoFrames(_video, (mediaTime) {
      _presentedFrames++;
      _lastPresentedMediaTime = mediaTime;
    });
  }

  final _video = web.HTMLVideoElement();
  final _changes = _Changes();

  /// Where it's drawn: the last of them has the element, which the page has
  /// only one place for.
  final _hosts = <web.Element>[];
  bool _disposed = false;

  /// Where a load starts, until the browser has opened it and can seek.
  Duration _from = Duration.zero;
  Completer<void>? _loading;

  /// It broke after it opened: [Watch] takes that as libmpv's end of a file
  /// the network brought no more of, and loads it again.
  bool _broken = false;
  Object? _failure;
  String? _sourceKind;
  int? _lastErrorCode;
  String? _lastErrorMessage;
  String? _lastPlayError;
  int _presentedFrames = 0;
  double? _lastPresentedMediaTime;
  void Function()? _cancelFrames;

  void _recordVideo(String event) {
    final at = _video.currentTime;
    final aheadSec = web_diag.bufferedAheadSeconds(_video);
    recordPlaybackEvent(
      'picture.$event at=${at.isFinite ? at.toStringAsFixed(1) : '?'}s '
      'rs=${_video.readyState} ns=${_video.networkState} ahead=${aheadSec.toStringAsFixed(1)}s',
    );
  }

  @override
  Listenable get changes => _changes;
  @override
  bool ready = false;
  @override
  bool loaded = false;
  @override
  Size? size;

  @override
  bool get seeking => _video.seeking;
  @override
  bool get ended => _broken || _video.ended;
  @override
  Duration get position => loaded ? _duration(_video.currentTime) : _from;

  /// A browser doesn't say what decodes it.
  @override
  bool? get hardware => null;

  @override
  Duration get ahead {
    final ranges = _video.buffered;
    final at = _video.currentTime;
    for (var i = 0; i < ranges.length; i++) {
      if (ranges.start(i) <= at && at <= ranges.end(i)) return _duration(ranges.end(i) - at);
    }
    return Duration.zero;
  }

  /// A browser says that it's fetching, not how fast.
  @override
  double? get fetching => _video.networkState == web.HTMLMediaElement.NETWORK_LOADING ? 0 : null;

  @override
  int get dropped => web_diag.videoPlaybackQuality(_video).dropped ?? 0;

  @override
  int get frames {
    if (_cancelFrames != null) return _presentedFrames;
    final q = web_diag.videoPlaybackQuality(_video);
    final total = q.total ?? 0;
    final drop = q.dropped ?? 0;
    return total > drop ? total - drop : total;
  }

  @override
  Object? get failure => _failure;

  @override
  Map<String, Object?> get diagnostics {
    final q = web_diag.videoPlaybackQuality(_video);
    final error = _video.error;
    final decoded = web_diag.decodedVideoBytes(_video);
    return {
      'loaded': loaded,
      'ready': ready,
      'broken': _broken,
      'connected': _video.isConnected,
      'paused': _video.paused,
      'ended': _video.ended,
      'seeking': _video.seeking,
      'readyState': _video.readyState,
      'networkState': _video.networkState,
      'currentTime': roundSeconds(_video.currentTime),
      if (_video.duration.isFinite && _video.duration > 0) 'duration': roundSeconds(_video.duration),
      'buffered': web_diag.bufferedRanges(_video),
      'bufferedAhead': roundSeconds(web_diag.bufferedAheadSeconds(_video)),
      'playbackRate': roundSeconds(_video.playbackRate),
      if (size != null) 'size': '${size!.width.round()}×${size!.height.round()}',
      if (q.total != null) 'totalFrames': q.total,
      if (q.dropped != null) 'droppedFrames': q.dropped,
      if (q.corrupted != null && q.corrupted! > 0) 'corruptedFrames': q.corrupted,
      if (_cancelFrames != null) 'presentedFrames': _presentedFrames,
      if (_lastPresentedMediaTime != null) 'lastPresentedMediaTime': roundSeconds(_lastPresentedMediaTime),
      'decodedBytes': ?decoded,
      if (_sourceKind != null) 'sourceKind': _sourceKind,
      if (error != null) 'errorCode': error.code else if (_lastErrorCode != null) 'errorCode': _lastErrorCode,
      if (error != null && error.message.isNotEmpty)
        'errorMessage': error.message
      else if (_lastErrorMessage != null && _lastErrorMessage!.isNotEmpty)
        'errorMessage': _lastErrorMessage,
      if (_lastPlayError != null) 'lastPlayError': _lastPlayError,
    };
  }

  void _changed() {
    if (!_disposed) _changes.changed();
  }

  void _opened() {
    final loading = _loading;
    if (loading == null) return;
    _loading = null;
    if (_from > Duration.zero) _video.currentTime = _from.inMicroseconds / Duration.microsecondsPerSecond;
    loaded = true;
    _sized();
    _recordVideo('loadedmetadata');
    loading.complete();
  }

  void _framed() {
    if (!loaded || ready) return;
    ready = true;
    _recordVideo('loadeddata');
    _changed();
  }

  void _sized() {
    final (w, h) = (_video.videoWidth, _video.videoHeight);
    if (w == 0 || h == 0) return;
    size = Size(w.toDouble(), h.toDouble());
    _changed();
  }

  void _failed() {
    final said = _video.error;
    // An emptied element says so too.
    if (said == null) return;
    _lastErrorCode = said.code;
    _lastErrorMessage = said.message;
    recordPlaybackEvent('picture.error code=${said.code} ${said.message}');
    final failure = SoundException(
      said.message.isEmpty ? 'The browser couldn’t play this video' : said.message,
      transient: said.code == web.MediaError.MEDIA_ERR_NETWORK,
    );
    _log.info('The browser gave up on the picture: code ${said.code}, ${said.message}');
    final loading = _loading;
    _loading = null;
    if (loading != null && !loading.isCompleted) {
      loading.completeError(failure);
    } else {
      _failure = failure;
      _broken = true;
      _changed();
    }
  }

  @override
  Future<void> load(Uri url, {required Duration from}) {
    if (_disposed) return Future.value();
    final loading = _loading = Completer();
    loaded = ready = _broken = false;
    _failure = null;
    _lastErrorCode = null;
    _lastErrorMessage = null;
    _lastPlayError = null;
    _presentedFrames = 0;
    _lastPresentedMediaTime = null;
    _sourceKind = sourceKindOf(url);
    _from = from;
    recordPlaybackEvent('picture.load ${_sourceKind ?? 'other'} from=${(from.inMilliseconds / 1000).toStringAsFixed(1)}s');
    _video
      ..crossOrigin = crossOriginOf(url)
      ..src = '$url'
      ..load();
    return loading.future;
  }

  @override
  Future<void> play() async {
    if (_disposed) return;
    // Muted, it needs no press first; one that's paused again meanwhile says
    // so here, and nobody minds.
    unawaited(_video.play().toDart.then<void>((_) {
      _lastPlayError = null;
    }, onError: (Object e) {
      final text = '$e';
      if (!text.contains('AbortError')) {
        _lastPlayError = text;
        recordPlaybackEvent('picture.play_rejected $text');
      }
      _log.fine('The picture didn’t start: $e');
    }));
  }

  @override
  Future<void> pause() async {
    if (!_disposed) _video.pause();
  }

  @override
  Future<void> seek(Duration position) async {
    if (_disposed || !loaded) return;
    _broken = false;
    _video.currentTime = position.inMicroseconds / Duration.microsecondsPerSecond;
  }

  @override
  Future<void> setSpeed(double speed) async {
    if (!_disposed) _video.playbackRate = speed;
  }

  /// Puts the element where it was last asked for.
  void _place() {
    if (_disposed) return;
    final host = _hosts.lastOrNull;
    if (host == null) return _video.remove();
    if (_video.parentElement == host) return;
    // Moved, a playing one stops.
    final playing = !_video.paused;
    host.append(_video);
    if (playing) unawaited(play());
  }

  @override
  Widget view() => _View(this);

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _cancelFrames?.call();
    _cancelFrames = null;
    final loading = _loading;
    _loading = null;
    if (loading != null && !loading.isCompleted) {
      loading.future.ignore();
      loading.completeError(const SoundException('interrupted'));
    }
    // Emptied, it lets go of what it fetched and of its decoder.
    _video
      ..pause()
      ..removeAttribute('src')
      ..load()
      ..remove();
    _hosts.clear();
    _changes.dispose();
  }
}

/// A place in the page for a picture's element.
final class _View extends StatefulWidget {
  const _View(this.picture);
  final _BrowserPicture picture;

  @override
  State<_View> createState() => _ViewState();
}

final class _ViewState extends State<_View> {
  web.Element? _host;

  void _leave(_BrowserPicture picture) {
    if (_host case final host?) {
      picture._hosts.remove(host);
      picture._place();
    }
  }

  @override
  void didUpdateWidget(_View old) {
    super.didUpdateWidget(old);
    if (identical(old.picture, widget.picture)) return;
    _leave(old.picture);
    if (_host case final host?) {
      widget.picture._hosts.add(host);
      widget.picture._place();
    }
  }

  @override
  void dispose() {
    _leave(widget.picture);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    tagName: 'div',
    onElementCreated: (element) {
      final host = _host = element as web.HTMLElement;
      host.style
        ..width = '100%'
        ..height = '100%'
        ..pointerEvents = 'none';
      widget.picture._hosts.add(host);
      widget.picture._place();
    },
  );
}

Picture openPicture() => _BrowserPicture();

const drawsPictures = true;

/// A browser's decoders are its own business.
bool get appleDecoders => false;

final _plays = <PictureCodec, bool>{};

/// Whether this browser plays [codec] in the file YouTube has it in. Safari
/// plays AV1 only where the hardware decodes it, and some browsers no H.264.
bool playsCodec(PictureCodec codec) => _plays[codec] ??= web.HTMLVideoElement().canPlayType(switch (codec) {
  PictureCodec.h264 => 'video/mp4; codecs="avc1.640028"',
  PictureCodec.vp9 => 'video/webm; codecs="vp09.00.40.08"',
  PictureCodec.av1 => 'video/mp4; codecs="av01.0.08M.08"',
}).isNotEmpty;
