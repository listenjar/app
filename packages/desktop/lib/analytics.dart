// Counting the app's use: that it was opened, that something played and, while
// it's in front or playing, that it's in use now. It goes to Listenjar's own
// duckfunnel (duckfunnel.yaml) under a random ID of this install, which
// outlives the app on the device, and never says what anyone listens to,
// searches for or adds (listenjar.com/privacy#use).
//
// Where the law wants it asked ([asksFirst]) nothing is counted, kept or sent
// until the listener allows it (count_prompt.dart). Elsewhere it's on.
// Settings has the switch; off, what this device sent is deleted.
//
// Only a build given a client (config.dart) counts, as duckfunnel's `app`
// client on every platform, the web included. One per process; no widgets
// here.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;
import 'dart:math';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart';
import 'browser.dart' if (dart.library.js_interop) 'browser_web.dart';
import 'config.dart';
import 'duckfunnel/api.dart';
import 'kept.dart';
import 'os.dart';

final _log = Logger('analytics');

/// The answer's key in the system credential store.
const _answerKey = 'analytics';

const _callTimeout = Duration(seconds: 30);

/// How often the app says it's in use, and tries again what couldn't be sent.
const _every = Duration(minutes: 1);

/// Windows come and go: not said again sooner than this.
const _soon = Duration(seconds: 45);

/// How many events wait to be sent, the oldest going first past it, and how
/// many go at once.
const _mostWaiting = 200;
const _mostAtOnce = 100;

const _day = Duration.millisecondsPerDay;

/// What the listener said: the [install] counted, none when they said no, and
/// one whose events are still to be deleted.
typedef _Answer = ({String? install, String? forgetting});

/// What plays: [episode] tells it from the others on this device.
typedef Playing = ({int episode, bool youtube, bool downloaded});

final class Analytics extends ChangeNotifier {
  Analytics(this._client, {required this.asks});

  final AnalyticsClient? _client;

  /// Whether to ask before counting, rather than after.
  final bool asks;

  /// What plays now, if anything.
  Playing? Function() playing = () => null;

  final _http = http.Client();
  final _life = CancellationToken();
  late final PublicApiClient _api = _apiClient(_client!, _http);
  Timer? _clock;
  String? _version;
  String? _osVersion;
  String? _browser;
  Future<void>? _preparing;

  /// Null until the listener, or the place, has answered; [_known] once it's
  /// been read.
  _Answer? _answer;
  var _known = false;

  /// Events to send, oldest first, kept in a file too ([_waitingFile]).
  final _waiting = <NewEvent>[];

  var _inFront = false;
  DateTime? _saidOnline;

  /// What was counted on the day, so it counts once.
  var _today = 0;
  var _opened = false;
  final _played = <int>{};

  /// Whether this build counts at all.
  bool get available => _client != null;

  /// Whether the listener is to be asked now.
  bool get asking => available && _known && _answer == null && asks;

  /// This install, while its use is counted.
  String? get install => _answer?.install;

  /// What it's doing, for `ext.listenjar.state` (log.dart).
  Map<String, Object?> get state => {
    'available': available,
    'asking': asking,
    'on': install != null,
    'waiting': _waiting.length,
  };

  CancellationToken _timeout() => _life.merge(TimeoutCancellationToken(_callTimeout));

  /// Reads what a previous run kept, and counts from then on if it may.
  Future<void> start() async {
    if (!available) return;
    await _prepare();
    _clock = Timer.periodic(_every, (_) {
      _sayOnline();
      unawaited(_catchUp());
    });
    await _know();
  }

  Future<void> _prepare() => _preparing ??= () async {
    final (version, hints, osVersion) = await (_appVersion(), browserClientHints(), _resolveOsVersion()).wait;
    _version = version;
    _osVersion = osVersion ?? hints.osVersion;
    _browser = hints.browser;
  }();

  /// Reads the answer. A store that won't say, as an iPhone's while locked, is
  /// asked again when the app comes to the front.
  Future<void> _know() async {
    if (!available || _known) return;
    await _prepare();
    if (_known || _life.isCancelled) return;
    try {
      final kept = await readKept(_answerKey, secret: false);
      if (_known || _life.isCancelled) return;
      _answer = kept == null ? null : _decodeAnswer(kept);
      if (install != null) await _readWaiting();
    } catch (e) {
      _log.info('Couldn’t read whether use may be counted', e);
      return;
    }
    _known = true;
    if (_answer == null && !asks) {
      await choose(true);
      return;
    }
    notifyListeners();
    _seen();
    played();
    unawaited(_catchUp());
  }

  /// The listener's choice, kept. False when it couldn't be: nothing changed.
  Future<bool> choose(bool yes) async {
    if (!available || !_known) return false;
    final before = _answer;
    if (before != null && (before.install != null) == yes) return true;
    final _Answer answer = yes
      ? (install: await _newInstall(), forgetting: before?.forgetting)
      : (install: null, forgetting: before?.install ?? before?.forgetting);
    // Two presses at once: the first is the answer.
    if (_answer != before) return (install != null) == yes;
    _answer = answer;
    if (!yes) _waiting.clear();
    notifyListeners();
    try {
      await keep(_answerKey, _encodeAnswer(answer), secret: false);
    } catch (e, stack) {
      _log.warning('Couldn’t keep whether use may be counted', e, stack);
      if (_answer == answer) _answer = before;
      notifyListeners();
      return false;
    }
    if (yes) {
      _today = 0;
      _seen();
      played();
    } else {
      await _keepWaiting();
    }
    unawaited(_catchUp());
    return true;
  }

  /// The app is in front of the listener, or no longer.
  void cameToFront() {
    _inFront = true;
    if (_known) {
      _seen();
    } else {
      unawaited(_know());
    }
  }

  void leftFront() => _inFront = false;

  void _seen() {
    if (install == null || !_inFront) return;
    _newDay();
    if (!_opened) {
      _opened = true;
      _count('app_opened');
    }
    _sayOnline();
  }

  /// Counts what plays now, if it hasn't yet today, as no more than what kind
  /// it is.
  void played() {
    if (install == null) return;
    final now = playing();
    if (now == null) return;
    _newDay();
    if (!_played.add(now.episode)) return;
    if (!_opened) {
      _opened = true;
      _count('app_opened');
    }
    _count('episode_played', {'kind': now.youtube ? 'youtube' : 'podcast', 'downloaded': now.downloaded});
    _sayOnline();
  }

  void _newDay() {
    final today = DateTime.now().millisecondsSinceEpoch ~/ _day;
    if (today == _today) return;
    _today = today;
    _opened = false;
    _played.clear();
  }

  void _count(String name, [Map<String, Object?>? properties]) {
    _waiting.add(NewEvent(
      id: _uuid(_random(), version: 4),
      name: name,
      time: DateTime.now().toUtc().toIso8601String(),
      install: install,
      os: _os,
      osVersion: _osVersion,
      browser: _browser,
      device: _device(),
      userAgent: browserUserAgent,
      appVersion: _version,
      properties: properties,
    ));
    if (_waiting.length > _mostWaiting) _waiting.removeRange(0, _waiting.length - _mostWaiting);
    unawaited(_keepWaiting());
    unawaited(_catchUp());
  }

  void _sayOnline() {
    final install = this.install;
    if (install == null || !_inFront && playing() == null) return;
    final now = DateTime.now();
    if (_saidOnline case final said? when now.difference(said).abs() < _soon) return;
    _saidOnline = now;
    unawaited(
      _api.sayOnline(body: Online(
        install: install, os: _os, osVersion: _osVersion, browser: _browser,
        device: _device(), userAgent: browserUserAgent,
      ))
        .asCancellable(_timeout())
        .then((_) {}, onError: (Object e) => _log.fine('Couldn’t say the app is in use', e)),
    );
  }

  Future<void>? _catching;

  /// Deletes what's to be deleted, then sends what waits. What couldn't go now
  /// goes within a minute, or at the next start.
  Future<void> _catchUp() => _catching ??= _sendAll().whenComplete(() => _catching = null);

  Future<void> _sendAll() async {
    try {
      while (_known && !_life.isCancelled) {
        if (_answer?.forgetting case final gone?) {
          await _api.forget(body: Forget(install: gone)).asCancellable(_timeout());
          if (_answer?.forgetting != gone) continue;
          _answer = (install: _answer?.install, forgetting: null);
          await keep(_answerKey, _encodeAnswer(_answer!), secret: false);
          continue;
        }
        if (_waiting.isEmpty) return;
        final some = _waiting.take(_mostAtOnce).toList();
        try {
          await _api.sendEvents(body: NewEvents(events: some)).asCancellable(_timeout());
        } on ApiStatusException catch (e) {
          if (e.statusCode == HttpStatus.tooManyRequests || e.statusCode >= HttpStatus.internalServerError) rethrow;
          // It never will take them.
          _log.warning('Events refused', e);
        }
        _waiting.removeWhere(some.contains);
        await _keepWaiting();
      }
    } on CancelledException {
      // Over, or too slow: the next minute's.
    } catch (e) {
      _log.info('Couldn’t send what was counted; it waits', e);
    }
  }

  Future<void> _readWaiting() async {
    try {
      final file = await _waitingFile();
      if (!await file.exists()) return;
      _waiting.insertAll(0, [for (final event in jsonDecode(await file.readAsString()) as List<Object?>) NewEvent.fromJson(event)]);
    } catch (e) {
      _log.info('Couldn’t read what was waiting to be sent', e);
    }
  }

  Future<void> _keeping = Future.value();

  Future<void> _keepWaiting() => _keeping = _keeping.then((_) async {
    try {
      final file = await _waitingFile();
      if (_waiting.isEmpty) {
        if (await file.exists()) await file.delete();
        return;
      }
      await file.parent.create(recursive: true);
      await file.writeAsString(jsonEncode(_waiting), flush: true);
    } catch (e) {
      _log.info('Couldn’t keep what waits to be sent', e);
    }
  });

  @override
  void dispose() {
    _clock?.cancel();
    _life.cancel();
    _http.close();
    super.dispose();
  }
}

Future<File> _waitingFile() async => File('${(await getApplicationSupportDirectory()).path}/analytics-events.json');

PublicApiClient _apiClient(AnalyticsClient client, http.Client http) {
  final credentials = 'Basic ${base64.encode(utf8.encode('${client.id}:${client.secret}'))}';
  return PublicApiClient(
    baseUri: client.url,
    send: (request) {
      request.headers['Authorization'] = credentials;
      return http.send(request);
    },
  );
}

String _encodeAnswer(_Answer answer) => jsonEncode({'install': answer.install, 'forgetting': answer.forgetting});

_Answer _decodeAnswer(String kept) {
  final {'install': install as String?, 'forgetting': forgetting as String?} = jsonDecode(kept) as Map<String, Object?>;
  return (install: install, forgetting: forgetting);
}

/// The system the app is built for; in a browser, none of them: duckfunnel
/// reads it from the browser's User-Agent instead.
final _os = System.values.where((s) => s.name == Platform.operatingSystem).firstOrNull;

/// A phone's screen is narrower than this, in logical pixels, as Android has it.
const _phoneWidth = 600;

/// What the app is on. A computer's system is only ever on a computer. A
/// phone's is on tablets too, and its screen tells them apart: the whole
/// screen's, not the window's, as an iPad shows the app in a part of it. In a
/// browser, the browser says (browser_web.dart).
Device? _device() {
  if (kIsWeb) return Device.values.where((d) => d.value == browserDevice).firstOrNull;
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) return Device.desktop;
  final display = PlatformDispatcher.instance.displays.firstOrNull;
  if (display == null || display.size.isEmpty) return null;
  return display.size.shortestSide / display.devicePixelRatio < _phoneWidth ? Device.phone : Device.tablet;
}

Future<String?> _appVersion() async {
  try {
    return (await packageInfo()).version;
  } catch (e) {
    _log.info('Couldn’t read the app’s version', e);
    return null;
  }
}

Future<String?> _resolveOsVersion() async {
  if (kIsWeb) return null;
  if (Platform.isAndroid) return androidVersion();
  if (Platform.isIOS || Platform.isMacOS) return _coarseVersion(Platform.operatingSystemVersion);
  if (Platform.isWindows) return _windowsVersion(Platform.operatingSystemVersion);
  if (Platform.isLinux) return _linuxVersion();
  return null;
}

String? _coarseVersion(String raw) {
  final match = RegExp(r'(\d{1,3})(?:\.(\d{1,2}))?').firstMatch(raw);
  if (match == null) return null;
  final major = match.group(1)!;
  final minor = match.group(2);
  return minor == null || minor == '0' ? major : '$major.$minor';
}

String? _windowsVersion(String raw) {
  if (RegExp(r'\(Build\s+(\d+)').firstMatch(raw) case final match?) {
    final build = int.tryParse(match.group(1)!) ?? 0;
    if (build >= 22000) return '11';
  }
  return switch (RegExp(r'\b(10\.0|6\.[123])\b').firstMatch(raw)?.group(1)) {
    '10.0' => '10',
    '6.3' => '8.1',
    '6.2' => '8',
    '6.1' => '7',
    _ => null,
  };
}

Future<String?> _linuxVersion() async {
  try {
    final file = File('/etc/os-release');
    if (await file.exists()) {
      String? id;
      String? versionId;
      for (final line in await file.readAsLines()) {
        if (line.startsWith('ID=')) id = _unquote(line.substring(3)).toLowerCase();
        if (line.startsWith('VERSION_ID=')) versionId = _unquote(line.substring(11));
      }
      if (id != null && RegExp(r'^[a-z0-9_-]{1,20}$').hasMatch(id)) {
        if (versionId != null && RegExp(r'^\d{1,3}(?:\.\d{1,2})?$').hasMatch(versionId)) return '$id $versionId';
        return id;
      }
    }
  } on Object {
    // Fall back to kernel release below.
  }
  return _coarseVersion(Platform.operatingSystemVersion);
}

String _unquote(String value) {
  final trimmed = value.trim();
  if (trimmed.length >= 2 && ((trimmed.startsWith('"') && trimmed.endsWith('"')) || (trimmed.startsWith("'") && trimmed.endsWith("'")))) {
    return trimmed.substring(1, trimmed.length - 1);
  }
  return trimmed;
}

/// An ID for this install: random, except on Android, which erases what an app
/// kept when it's removed. There it's made of the ID Android gives this app
/// alone on this device, which a reinstall doesn't change.
Future<String> _newInstall() async {
  if (Platform.isAndroid) {
    try {
      if (androidId() case final id?) return _uuid(sha256.convert(utf8.encode('listenjar install $id')).bytes, version: 8);
    } catch (e) {
      _log.warning('Couldn’t read Android’s ID', e);
    }
  }
  return _uuid(_random(), version: 4);
}

List<int> _random() {
  final random = Random.secure();
  return [for (var i = 0; i < 16; i++) random.nextInt(256)];
}

/// The UUID of [bytes]' first 16 (RFC 9562).
String _uuid(List<int> bytes, {required int version}) {
  final hex = [
    for (final (i, byte) in bytes.take(16).indexed)
      (switch (i) {
        6 => byte & 0x0f | version << 4,
        8 => byte & 0x3f | 0x80,
        _ => byte,
      }).toRadixString(16).padLeft(2, '0'),
  ].join();
  return [hex.substring(0, 8), hex.substring(8, 12), hex.substring(12, 16), hex.substring(16, 20), hex.substring(20)].join('-');
}

/// Whether the law wants a yes first where this device seems to be, as it does in
/// the EU, the EEA and the UK (the rule listenjar.com goes by too). Its clock says
/// where that is, as its region doesn't (US English in Berlin, British English in
/// Moscow): they turn it at the same moment, 01:00 UTC on March's last Sunday. The
/// region tells them from the neighbors who turn it with them.
bool asksFirst() {
  final region = PlatformDispatcher.instance.locale.countryCode;
  final year = DateTime.now().year;
  final spring = DateTime.utc(year, 3, 31 - DateTime.utc(year, 3, 31).weekday % 7, 1);
  Duration offset(Duration from) => spring.add(from).toLocal().timeZoneOffset;
  final winter = offset(const Duration(minutes: -30));
  final turns = offset(const Duration(minutes: 30)) - winter == const Duration(hours: 1);
  if (turns && winter.inHours >= -1 && winter.inHours <= 2) return !_neighbors.contains(region);
  if (_unturned.contains(region)) return true;
  // Where those are, devices mostly say France.
  return region == 'FR' && !turns && const {-4, -3, 3, 4}.contains(winter.inHours);
}

/// Europe's clock without Europe's question.
final _neighbors = {...'AD AL BA CH FO GG IM JE MC MD ME MK RS SM UA VA XK'.split(' ')};

/// Iceland and France's outermost regions, which never turn the clock.
final _unturned = {...'IS GF GP MF MQ RE YT'.split(' ')};
