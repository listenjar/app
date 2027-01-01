// Privacy-safe playback diagnostics, event trail, and hang reporting: captures
// audio/video element state, stream/SW/tunnel health, page conditions, and the
// last few dozen playback events so silent stalls and frozen frames on the web
// can be diagnosed in kaput without ever naming a person, show, episode or URL.
import 'dart:collection';

import 'package:flutter/foundation.dart' show kIsWeb;

import 'playback_diagnostics_stub.dart' if (dart.library.js_interop) 'playback_diagnostics_web.dart' as platform;

/// A playback stall, silent audio, or frozen video caught by a watchdog.
final class PlaybackHang implements Exception {
  const PlaybackHang(this.type, this.message, {required this.reason, this.context});

  /// Stable issue type sent to kaput (never minified).
  final String type;
  final String message;

  /// Machine-readable cause recorded in diagnostic context.
  final String reason;
  final Map<String, Object?>? context;

  @override
  String toString() => message;
}

/// Live snapshot providers registered by the active playback components.
Map<String, Object?>? Function()? playbackAudioSnapshot;
Map<String, Object?>? Function()? playbackVideoSnapshot;
Map<String, Object?>? Function()? playbackPlayerSnapshot;
Map<String, Object?>? Function()? playbackStreamSnapshot;

/// Whether YouTube's streams come at a fair pace: half a megabyte in the last
/// ten seconds.
bool get streamFlows => switch (playbackStreamSnapshot?.call()) {
  {'bytesLast10s': final int bytes} => bytes >= 512 << 10,
  _ => false,
};

const _maxEvents = 32;
final _clock = Stopwatch()..start();
final _events = Queue<({int atMs, String text})>();

/// Records a short, privacy-safe playback event in the in-memory ring buffer.
void recordPlaybackEvent(String text) {
  if (!kIsWeb) return;
  _events.add((atMs: _clock.elapsedMilliseconds, text: text));
  while (_events.length > _maxEvents) {
    _events.removeFirst();
  }
}

/// Recent playback events formatted with relative timestamps (`-3.4s ...`).
List<String> recentPlaybackEvents() {
  final now = _clock.elapsedMilliseconds;
  return [
    for (final event in _events) '-${((now - event.atMs) / 1000).toStringAsFixed(1)}s ${event.text}',
  ];
}

/// Classifies a media URL without retaining its host, path, query, or IDs.
String? sourceKindOf(Uri? url) {
  if (url == null) return null;
  if (url.isScheme('blob')) return 'local_blob';
  if (url.isScheme('file')) return 'local_file';
  if (kIsWeb && url.origin == Uri.base.origin && url.path.startsWith('/stream/')) return 'youtube_stream';
  if (url.path.toLowerCase().endsWith('.m3u8')) return 'hls';
  if (url.host == 'media.listenjar.com' || url.host.endsWith('.listenjar.com')) return 'cloud_audio';
  if (url.isScheme('http') || url.isScheme('https')) return 'podcast_direct';
  return 'other';
}

/// Rounds [seconds] to two decimals for compact, readable diagnostic snapshots.
double? roundSeconds(num? seconds) =>
  seconds == null || !seconds.isFinite ? null : (seconds * 100).roundToDouble() / 100;

/// Whether the browser currently reports network connectivity.
bool get isBrowserOnline => platform.isBrowserOnline;

/// Whether the page is currently visible (not a background tab or minimized).
bool get isPageVisible => platform.isPageVisible;

/// Starts sampling page event-loop lag and coarse battery state while playback is active.
void beginPlaybackMonitoring() => platform.beginPlaybackMonitoring();

/// Stops sampling page event-loop lag once playback goes idle.
void endPlaybackMonitoring() => platform.endPlaybackMonitoring();

/// Captures a complete, privacy-safe diagnostic snapshot of web playback state.
Map<String, Object?>? capturePlaybackContext({
  String? reason,
  Map<String, Object?>? audioExtra,
  Map<String, Object?>? videoExtra,
}) {
  if (!kIsWeb) return null;
  final audio = <String, Object?>{
    ...?playbackAudioSnapshot?.call(),
    ...?audioExtra,
  };
  final video = <String, Object?>{
    ...?playbackVideoSnapshot?.call(),
    ...?videoExtra,
  };
  final player = playbackPlayerSnapshot?.call();
  final stream = playbackStreamSnapshot?.call();
  final page = platform.pageDiagnostics();
  final events = recentPlaybackEvents();
  final out = <String, Object?>{
    'reason': ?reason,
    if (audio.isNotEmpty) 'audio': audio,
    if (video.isNotEmpty) 'video': video,
    if (player != null && player.isNotEmpty) 'player': player,
    if (stream != null && stream.isNotEmpty) 'stream': stream,
    if (page != null && page.isNotEmpty) 'page': page,
    if (events.isNotEmpty) 'events': events,
  };
  return out.isEmpty ? null : out;
}
