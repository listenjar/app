// What the app is doing, for whoever debugs it.
//
// Each area logs through a Logger of its own (`Logger('youtube')`). Every
// record goes to DevTools' Logging view; outside release builds, records of
// level FINE and up also go to the console that `flutter run` prints.
//
// Every build, release too, keeps records of level FINER and up on the
// device ([keepLog]): logs/listenjar.log in the app's support directory, and
// the one before it in listenjar.1.log, at most [_fileBytes] each, without
// the links' queries (YouTube's carry the listener's address). Nothing sends
// them; Settings saves or shares them ([diagnosticLog]). Of the errors among
// them, what says nothing of the listener goes to Listenjar from a release
// (diagnostics.dart). On a Mac and Linux,
// SIGUSR1 has a running app write what it's doing to logs/state.json, so an
// installed release can be asked (`moon run app:diagnose`).
//
// HTTP requests are logged by their
// callers (`youtube.http`), not through DevTools' Network view: dart:io's
// HTTP profiler keeps each response body as a List<int>, 8 bytes per byte,
// so streaming and downloading media grew the heap by gigabytes.
//
// [traced] times async work. The work shows as a task in DevTools'
// Performance view, and work still waiting after a while says so in the
// log, so a hang names itself.
//
// Outside release, tools that speak the VM service (the Dart MCP server's
// `vm_service callMethod`, DevTools) can ask the running app directly:
//   ext.listenjar.log      recent records; `since` a sequence number,
//                          `level` (default FINE), `logger` a name prefix
//   ext.listenjar.running  traced work not finished yet, oldest first
//   ext.listenjar.state    what the app is doing (main.dart's appState)
//   ext.listenjar.control  drives the app, then answers as state does:
//                          `action` play (`episode` an id, or a `show`'s
//                          newest), mute (as its speaker does; `on=false`
//                          to hear it again),
//                          transcript (`retry`, or `choose` a track),
//                          pause, stop, seek (`seconds`), sync (with the
//                          backend, now), refresh, add (a YouTube `url`
//                          `into` a podcast of the listener's own: a
//                          Cloud feed id or `local:<show>`; the first in
//                          the Cloud if not given), create (a podcast of
//                          their own called `title`, in the Cloud if
//                          `cloud` is true, else on this device), video (a
//                          YouTube video `url`, looked up and played as
//                          Search does), restart (quits and opens again),
//                          rss (a podcast's RSS feed `url`), follow (a
//                          YouTube playlist or channel `url`, on this
//                          device), unfollow (`show`), visibility (a
//                          podcast of their own, `feed`, made `to` public
//                          or private), open (a `feed` or `show` id, a
//                          YouTube `link`, `settings`, `nowPlaying`,
//                          `upNext`, a `section` (library, downloads…),
//                          `plans`, `newPodcast` or `search` a query, of YouTube
//                          if `youtube` is true), watch (the episode
//                          playing on its Video tab, or `to` audio),
//                          download (`episode`), drag (a pointer `kind`
//                          touch, mouse or trackpad from `x`,`y` by
//                          `dx`,`dy` over `ms`), scroll (the scroll view
//                          under `x`,`y` by `dy`, with no fling), tap (the
//                          button whose tooltip is `label`, or the text
//                          that says it), queue (the `count` newest
//                          episodes of a `show` at the end of Up Next),
//                          key (`key` up, down, left, right, space, enter,
//                          f, escape, tab or 0 to 9, to whatever has focus,
//                          with Option held if `alt` is true; the window may
//                          be behind others), window (`width` × `height`, a
//                          phone's too), signIn (`email`, `password`),
//                          sleep (in `minutes`, at the `end`, or `off`) or
//                          checkout (what a plan arriving from Stripe
//                          Checkout opens: an RSS plan's welcome sheet)
//   ext.listenjar.screenshot  the window as it's drawn now, a PNG at
//                          `path` (default one in the app's temp
//                          directory, which a sandbox allows), at `scale`
//                          times its logical size (default the screen's);
//                          answers where it wrote it
// SEVERE records and uncaught errors are reported as Flutter errors, so
// they show where runtime errors show (the MCP's `get_runtime_errors`).
import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io' hide Platform;
import 'dart:ui' as ui;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'backups.dart' if (dart.library.js_interop) 'backups_web.dart';
import 'os.dart';

export 'package:logging/logging.dart' show Level, Logger;

/// The last records, for `ext.listenjar.log`.
final _recent = Queue<LogRecord>();
const _keep = 1000;

/// Traced work not finished yet, by when it started.
final _running = <int, (Logger, String, Stopwatch)>{};
var _runs = 0;

/// Called once, first thing in main(). [state] answers
/// `ext.listenjar.state`; [control] takes `ext.listenjar.control`'s
/// parameters, which then answers with [state].
void startLogging({required Map<String, Object?> Function() state, required void Function(Map<String, String>) control}) {
  Logger.root.level = kReleaseMode ? Level.FINER : Level.ALL;
  Logger.root.onRecord.listen(_write);
  _state = state;
  if (kReleaseMode) {
    final show = FlutterError.onError;
    FlutterError.onError = (details) {
      _uncaught.severe('Flutter error', details.exception, details.stack);
      show?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      _uncaught.severe('Uncaught error', error, stack);
      return false;
    };
    return;
  }
  // Uncaught errors from futures and streams, which otherwise only print.
  PlatformDispatcher.instance.onError = (error, stack) {
    FlutterError.reportError(FlutterErrorDetails(exception: error, stack: stack, library: 'an uncaught async error'));
    return true;
  };
  _extension('log', _logExtension);
  _extension('running', (_) => {'running': _runningNow()});
  _extension('state', (_) => state());
  _extension('control', (parameters) {
    control(parameters);
    return state();
  });
  developer.registerExtension('ext.listenjar.screenshot', (method, parameters) async {
    try {
      return developer.ServiceExtensionResponse.result(jsonEncode(await _screenshot(parameters)));
    } catch (e, stack) {
      return developer.ServiceExtensionResponse.error(developer.ServiceExtensionResponse.extensionError, '$e\n$stack');
    }
  });
}

List<Object?> _runningNow() => [
  for (final (log, what, watch) in _running.values) {'logger': log.fullName, 'what': what, 'for': _took(watch)},
];

/// Where what nothing caught is logged (diagnostics.dart reports it as such).
const uncaughtLogger = 'uncaught';
final _uncaught = Logger(uncaughtLogger);

/// What the app is doing, as [startLogging] was given it.
late final Map<String, Object?> Function() _state;

/// Where the kept records go, and the file of them open.
Directory? _logs;
RandomAccessFile? _file;
var _fileLength = 0;
const _fileBytes = 2 << 20;
const _recordLength = 4000;
const _stackLines = 8;

/// Starts keeping records on the device, with those so far. Called once, in
/// main(): UI tests, which run the rest, keep none.
Future<void> keepLog() async {
  try {
    final logs = await unbacked(Directory('${(await getApplicationSupportDirectory()).path}/logs'));
    _logs = logs;
    _openFile();
    Logger('app').info('Started on ${Platform.operatingSystem} ${Platform.operatingSystemVersion}, ${kReleaseMode ? 'release' : kProfileMode ? 'profile' : 'debug'}');
    _recent.forEach(_keepRecord);
    _keeping = true;
    if (Platform.isMacOS || Platform.isLinux) ProcessSignal.sigusr1.watch().listen((_) => _writeState());
    unawaited(logSpace());
  } catch (e) {
    Logger('app').warning('No log is kept', e);
  }
}

/// Past the records that were there before the file was.
var _keeping = false;

void _openFile() {
  final path = '${_logs!.path}/listenjar.log';
  final file = File(path).openSync(mode: FileMode.append);
  unbackedFile(path);
  _file = file;
  _fileLength = file.lengthSync();
}

void _keepRecord(LogRecord r) {
  final file = _file;
  if (file == null || r.level < Level.FINER) return;
  try {
    if (_fileLength > _fileBytes) {
      file.closeSync();
      _file = null;
      File('${_logs!.path}/listenjar.log').renameSync('${_logs!.path}/listenjar.1.log');
      _openFile();
    }
    final error = r.error == null ? '' : ': ${r.error}';
    final stack = r.stackTrace == null || r.level < Level.WARNING ? '' : '\n${r.stackTrace.toString().trimRight().split('\n').take(_stackLines).join('\n')}';
    var line = withoutQueries('${r.time.toIso8601String()} ${r.level.name.padRight(7)} ${r.loggerName}  ${r.message}$error$stack');
    if (line.length > _recordLength) line = '${line.substring(0, _recordLength)}…';
    final bytes = utf8.encode('$line\n');
    _file!.writeFromSync(bytes);
    _fileLength += bytes.length;
  } on FileSystemException {
    // A full disk: the app goes on without its log.
    _file = null;
  }
}

/// [text], its links without what follows their `?`.
String withoutQueries(String text) => text.replaceAllMapped(_query, (m) => '${m[1]}?…');
final _query = RegExp(r'''(\bhttps?://[^\s?"'<>]+)\?[^\s"'<>]*''');

String _stateNow() => withoutQueries(
  const JsonEncoder.withIndent('  ', _asText).convert({'at': DateTime.now().toIso8601String(), 'running': _runningNow(), 'state': _state()}),
);

Object? _asText(Object? o) => '$o';

void _writeState() {
  try {
    File('${_logs!.path}/state.new').writeAsStringSync(_stateNow());
    File('${_logs!.path}/state.new').renameSync('${_logs!.path}/state.json');
  } catch (e, stack) {
    _uncaught.warning('Writing the state failed', e, stack);
  }
}

/// What's kept, oldest first, after what the app is doing now: for the
/// listener to hand to whoever helps them.
Future<String> diagnosticLog() async {
  final parts = [_stateNow()];
  for (final name in const ['listenjar.1.log', 'listenjar.log']) {
    final file = File('${_logs?.path}/$name');
    if (await file.exists()) parts.add(utf8.decode(await file.readAsBytes(), allowMalformed: true));
  }
  return parts.join('\n\n');
}

/// The first window's picture, as `ext.listenjar.screenshot` writes it.
Future<Map<String, Object?>> _screenshot(Map<String, String> parameters) async {
  final path = parameters['path'] ?? '${Directory.systemTemp.path}/listenjar-screenshot.png';
  // A window behind others gets no frames, so its animations stand still:
  // draw it for a moment, letting them settle.
  final settle = Stopwatch()..start();
  while (settle.elapsedMilliseconds < 600) {
    SchedulerBinding.instance.scheduleForcedFrame();
    await SchedulerBinding.instance.endOfFrame.timeout(const Duration(seconds: 1), onTimeout: () {});
    await Future<void>.delayed(const Duration(milliseconds: 16));
  }
  final view = RendererBinding.instance.renderViews.first;
  // The view's own root layer: `debugLayer` is the same one, but debug
  // builds alone keep it, and profile builds answer here too.
  // ignore: invalid_use_of_protected_member
  final layer = view.layer! as OffsetLayer;
  // The root layer already scales logical pixels to the screen's.
  final ratio = view.flutterView.devicePixelRatio;
  final scale = double.tryParse(parameters['scale'] ?? '') ?? ratio;
  final image = await layer.toImage(Offset.zero & view.size * ratio, pixelRatio: scale / ratio);
  try {
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(path).writeAsBytes(png!.buffer.asUint8List());
    return {'path': path, 'width': image.width, 'height': image.height};
  } finally {
    image.dispose();
  }
}

void _extension(String name, Map<String, Object?> Function(Map<String, String> parameters) answer) {
  developer.registerExtension('ext.listenjar.$name', (method, parameters) async {
    try {
      return developer.ServiceExtensionResponse.result(jsonEncode(answer(parameters), toEncodable: (o) => '$o'));
    } catch (e, stack) {
      return developer.ServiceExtensionResponse.error(developer.ServiceExtensionResponse.extensionError, '$e\n$stack');
    }
  });
}

Map<String, Object?> _logExtension(Map<String, String> parameters) {
  final since = int.tryParse(parameters['since'] ?? '') ?? -1;
  final name = parameters['level']?.toUpperCase() ?? 'FINE';
  final level = Level.LEVELS.firstWhere((l) => l.name == name, orElse: () => Level.FINE);
  final prefix = parameters['logger'] ?? '';
  return {
    'last': _recent.isEmpty ? since : _recent.last.sequenceNumber,
    'records': [
      for (final r in _recent)
        if (r.sequenceNumber > since && r.level >= level && r.loggerName.startsWith(prefix))
          {
            'seq': r.sequenceNumber,
            'time': r.time.toIso8601String(),
            'level': r.level.name,
            'logger': r.loggerName,
            'message': r.message,
            if (r.error != null) 'error': '${r.error}',
          },
    ],
  };
}

void _write(LogRecord r) {
  _recent.add(r);
  if (_recent.length > _keep) _recent.removeFirst();
  if (_keeping) _keepRecord(r);
  developer.log(
    r.message,
    time: r.time,
    sequenceNumber: r.sequenceNumber,
    level: r.level.value,
    name: r.loggerName,
    error: r.error,
    stackTrace: r.stackTrace,
  );
  if (kReleaseMode || r.level < Level.FINE) return;
  if (r.level >= Level.SEVERE) {
    // Printed by Flutter's error reporting, and seen by error tools.
    FlutterError.reportError(FlutterErrorDetails(
      exception: r.error ?? r.message,
      stack: r.stackTrace,
      library: r.loggerName,
      context: r.error == null ? null : ErrorDescription(r.message),
    ));
    return;
  }
  final time = r.time.toIso8601String().substring(11, 23);
  final error = r.error == null ? '' : ': ${r.error}';
  debugPrint('$time ${r.level.name.padRight(7)} ${r.loggerName}  ${r.message}$error');
}

/// Runs [body] as [what] on [log]: how long it took and how it ended, with
/// [describe] saying what it returned. It warns every [slowAfter] while it
/// waits.
Future<T> traced<T>(
  Logger log,
  String what,
  Future<T> Function() body, {
  String Function(T result)? describe,
  Duration slowAfter = const Duration(seconds: 10),
}) async {
  final task = developer.TimelineTask(filterKey: log.fullName)..start(what);
  final watch = Stopwatch()..start();
  final run = _runs++;
  _running[run] = (log, what, watch);
  log.finest('$what…');
  final slow = Timer.periodic(slowAfter, (_) => log.warning('$what: still waiting after ${_took(watch)}'));
  try {
    final result = await body();
    final said = describe == null ? '' : ' → ${describe(result)}';
    log.fine('$what in ${_took(watch)}$said');
    return result;
  } on CancelledException {
    log.fine('$what cancelled after ${_took(watch)}');
    rethrow;
  } catch (e) {
    // Owning boundaries log unrecovered failures as warnings (diagnostics.dart).
    log.info('$what failed after ${_took(watch)}: $e');
    rethrow;
  } finally {
    slow.cancel();
    _running.remove(run);
    task.finish();
  }
}

String _took(Stopwatch watch) {
  final ms = watch.elapsedMilliseconds;
  return ms < 1000 ? '${ms}ms' : '${(ms / 1000).toStringAsFixed(1)}s';
}
