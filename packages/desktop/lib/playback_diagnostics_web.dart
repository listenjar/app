// Browser page and HTMLMediaElement telemetry helpers for web playback
// diagnostics (playback_diagnostics.dart). Everything here is read-only and
// coarse-grained so nothing identifies a person or disrupts cross-origin media.
import 'dart:async';
import 'dart:collection';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:math';

import 'package:web/web.dart' as web;

bool get isBrowserOnline => web.window.navigator.onLine;
bool get isPageVisible => web.document.visibilityState == 'visible';

const _lagInterval = Duration(seconds: 1);
const _lagWindow = 10;

Timer? _lagTimer;
Stopwatch? _lagWatch;
final _lagSamples = Queue<int>();
int _monitorRefs = 0;

bool _batteryRequested = false;
String? _batteryBucket;
bool? _batteryCharging;

void beginPlaybackMonitoring() {
  _monitorRefs++;
  if (_lagTimer == null) {
    final watch = _lagWatch = Stopwatch()..start();
    _lagSamples.clear();
    _lagTimer = Timer.periodic(_lagInterval, (_) {
      final lag = max(0, watch.elapsedMilliseconds - _lagInterval.inMilliseconds);
      watch
        ..reset()
        ..start();
      _lagSamples.add(lag);
      while (_lagSamples.length > _lagWindow) {
        _lagSamples.removeFirst();
      }
    });
  }
  if (!_batteryRequested) {
    _batteryRequested = true;
    unawaited(_watchBattery());
  }
}

void endPlaybackMonitoring() {
  if (_monitorRefs > 0) _monitorRefs--;
  if (_monitorRefs > 0) return;
  _lagTimer?.cancel();
  _lagTimer = null;
  _lagWatch?.stop();
  _lagWatch = null;
}

Future<void> _watchBattery() async {
  try {
    final nav = web.window.navigator as JSObject;
    final fn = nav['getBattery'];
    if (fn == null || !fn.typeofEquals('function')) return;
    final promise = nav.callMethod<JSPromise<JSObject>>('getBattery'.toJS);
    final battery = await promise.toDart;
    void read() {
      final level = _jsDouble(battery, 'level');
      _batteryBucket = switch (level) {
        null => null,
        <= 0.05 => 'critical',
        <= 0.15 => 'low',
        <= 0.50 => 'medium',
        _ => 'high',
      };
      _batteryCharging = _jsBool(battery, 'charging');
    }

    read();
    final listener = ((web.Event _) => read()).toJS;
    battery.callMethod<JSAny?>('addEventListener'.toJS, 'levelchange'.toJS, listener);
    battery.callMethod<JSAny?>('addEventListener'.toJS, 'chargingchange'.toJS, listener);
  } catch (_) {
    // Battery API unavailable or blocked by permissions policy.
  }
}

Map<String, Object?> pageDiagnostics() {
  final nav = web.window.navigator as JSObject;
  String? networkType;
  bool? saveData;
  final conn = nav['connection'];
  if (conn != null && conn.typeofEquals('object')) {
    final obj = conn as JSObject;
    networkType = _jsString(obj, 'effectiveType');
    saveData = _jsBool(obj, 'saveData');
  }
  final maxLag = _lagSamples.isEmpty ? null : _lagSamples.reduce(max);
  return {
    'visibility': web.document.visibilityState,
    'focused': web.document.hasFocus(),
    'online': web.window.navigator.onLine,
    'eventLoopLagMs': ?maxLag,
    if (_batteryBucket != null) 'battery': _batteryBucket,
    if (_batteryCharging != null) 'batteryCharging': _batteryCharging,
    'networkType': ?networkType,
    'saveData': ?saveData,
  };
}

/// Decoded compressed audio bytes reported by Chromium/WebKit (`null` where unsupported).
int? decodedAudioBytes(web.HTMLMediaElement media) => _jsInt(media as JSObject, 'webkitAudioDecodedByteCount');

/// Decoded compressed video bytes reported by Chromium/WebKit (`null` where unsupported).
int? decodedVideoBytes(web.HTMLMediaElement media) => _jsInt(media as JSObject, 'webkitVideoDecodedByteCount');

/// Browser-reported audio track count (`null` where `audioTracks` is unsupported).
int? enabledAudioTracks(web.HTMLMediaElement media) {
  final tracks = (media as JSObject)['audioTracks'];
  if (tracks == null || !tracks.typeofEquals('object')) return null;
  final obj = tracks as JSObject;
  final length = _jsInt(obj, 'length');
  if (length == null) return null;
  var enabled = 0;
  for (var i = 0; i < length; i++) {
    final track = obj.getProperty(i.toJS);
    if (track != null && track.typeofEquals('object') && _jsBool(track as JSObject, 'enabled') == true) {
      enabled++;
    }
  }
  return enabled;
}

/// Video playback quality counters (`null` fields where unsupported).
({int? total, int? dropped, int? corrupted}) videoPlaybackQuality(web.HTMLVideoElement video) {
  try {
    final fn = (video as JSObject)['getVideoPlaybackQuality'];
    if (fn != null && fn.typeofEquals('function')) {
      final quality = video.getVideoPlaybackQuality();
      return (
        total: quality.totalVideoFrames,
        dropped: quality.droppedVideoFrames,
        corrupted: quality.corruptedVideoFrames,
      );
    }
  } catch (_) {}
  final obj = video as JSObject;
  return (
    total: _jsInt(obj, 'webkitDecodedFrameCount') ?? _jsInt(obj, 'mozDecodedFrames'),
    dropped: _jsInt(obj, 'webkitDroppedFrameCount'),
    corrupted: null,
  );
}

/// Subscribes to `video.requestVideoFrameCallback` when supported; returns a
/// cancel callback, or `null` if the browser does not expose it.
void Function()? watchVideoFrames(web.HTMLVideoElement video, void Function(double? mediaTime) onFrame) {
  final obj = video as JSObject;
  final requestFn = obj['requestVideoFrameCallback'];
  if (requestFn == null || !requestFn.typeofEquals('function')) return null;
  var cancelled = false;
  int? pendingId;
  late final JSFunction step;
  void schedule() {
    if (cancelled) return;
    try {
      final id = obj.callMethod<JSNumber>('requestVideoFrameCallback'.toJS, step);
      pendingId = id.toDartInt;
    } catch (_) {
      cancelled = true;
    }
  }

  step = ((JSAny? _, JSAny? metadata) {
    pendingId = null;
    if (cancelled) return;
    final mediaTime = metadata != null && metadata.typeofEquals('object') ? _jsDouble(metadata as JSObject, 'mediaTime') : null;
    onFrame(mediaTime);
    schedule();
  }).toJS;
  schedule();
  return () {
    cancelled = true;
    final id = pendingId;
    pendingId = null;
    if (id == null) return;
    final cancelFn = obj['cancelVideoFrameCallback'];
    if (cancelFn != null && cancelFn.typeofEquals('function')) {
      try {
        obj.callMethod<JSAny?>('cancelVideoFrameCallback'.toJS, id.toJS);
      } catch (_) {}
    }
  };
}

/// Compact representation of [media.buffered] ranges (up to 6 ranges, in seconds).
List<String> bufferedRanges(web.HTMLMediaElement media) {
  final ranges = media.buffered;
  final count = min(ranges.length, 6);
  return [
    for (var i = 0; i < count; i++) '${ranges.start(i).toStringAsFixed(1)}-${ranges.end(i).toStringAsFixed(1)}',
  ];
}

/// Seconds buffered past `media.currentTime`.
double bufferedAheadSeconds(web.HTMLMediaElement media) {
  final ranges = media.buffered;
  final at = media.currentTime;
  for (var i = 0; i < ranges.length; i++) {
    if (ranges.start(i) <= at + 0.1 && at <= ranges.end(i)) {
      return max(0, ranges.end(i) - at);
    }
  }
  return 0;
}

int? _jsInt(JSObject obj, String key) {
  final raw = obj[key];
  if (raw == null || !raw.typeofEquals('number')) return null;
  final value = (raw as JSNumber).toDartDouble;
  return value.isFinite && value >= 0 ? value.round() : null;
}

double? _jsDouble(JSObject obj, String key) {
  final raw = obj[key];
  if (raw == null || !raw.typeofEquals('number')) return null;
  final value = (raw as JSNumber).toDartDouble;
  return value.isFinite ? value : null;
}

bool? _jsBool(JSObject obj, String key) {
  final raw = obj[key];
  return raw != null && raw.typeofEquals('boolean') ? (raw as JSBoolean).toDart : null;
}

String? _jsString(JSObject obj, String key) {
  final raw = obj[key];
  return raw != null && raw.typeofEquals('string') ? (raw as JSString).toDart : null;
}
