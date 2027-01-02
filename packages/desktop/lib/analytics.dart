// Counting the app's use: that it was opened, that something played, that it
// put an episode in the listener's RSS feed and, while it's in front or
// playing, that it's in use now. It goes to Listenjar's own duckfunnel
// (duckfunnel.yaml) under a random ID of this install, which outlives the app
// on the device, and never says what anyone listens to, searches for or adds
// (listenjar.com/privacy#use).
//
// Someone used the app on a UTC day, duckfunnel's active events, if it said
// any of them: `app_opened`, once a day while the app is in front of them, its
// window or its tray menu; `episode_played`, once a day for each episode that
// plays; or `episode_synced`, once a day it puts an episode in one of their
// RSS feeds, in front or not: from the tray with its window closed, or in a
// job Android started with no window (schedule.dart). A start that does none
// of that, as a tray's or a background job's with nothing new, says nothing.
// Each minute says them again for whoever still has it in front or playing,
// so a day that begins while they do counts them too.
//
// Buying a plan has two steps here, each counted every time: `plans_opened`,
// the plans sheet (plans.dart), and `plan_sign_in_shown`, its step that asks
// whoever is signed out to sign in. Both say where the sheet opened from
// (PlansFrom), and the plan and price it was on; neither says which show or
// video led there.
//
// Turning a show's notifications on is counted each time too, as
// `notifications_turned_on`: where the listener did it (NotifyFrom in
// notifications_page.dart), never for which show. Turning them off isn't.
//
// Times are the server's: its answers say its clock, and an event goes stamped
// by it, as one this device's clock put in the server's future or a month
// back would be dropped. What it refuses goes again in halves until the one
// it refuses is alone, and only that one is dropped. Both, and what it drops,
// are reported (diagnostics.dart).
//
// Where the law wants it asked ([asksFirst]) nothing is counted, kept or sent
// until the listener allows it (count_prompt.dart). Elsewhere it's on.
// Settings has the switch; off, what this device sent is deleted.
//
// Only a build given a client (config.dart) counts, as duckfunnel's `app`
// client on every platform, the web included. One per process, or per job
// Android starts without the app; no widgets here.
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

/// The key of the install listenjar.com was told of, in a browser
/// ([Analytics._joinSite]).
const _siteKey = 'analytics-site';

const _callTimeout = Duration(seconds: 30);

/// Windows come and go: not said again sooner than this.
const _soon = Duration(seconds: 45);

/// How many events wait to be sent, the oldest going first past it, and how
/// many go at once.
const _mostWaiting = 200;
const _mostAtOnce = 100;

const _day = Duration.millisecondsPerDay;

/// A device's clock this far from the server's is wrong, not just slow to
/// hear from: the server's clock goes on its events.
const _offClock = Duration(minutes: 2);

/// What the listener said: the [install] counted, none when they said no, and
/// one whose events are still to be deleted.
typedef _Answer = ({String? install, String? forgetting});

/// What plays: [episode] tells it from the others on this device.
typedef Playing = ({int episode, bool youtube, bool downloaded});

final class Analytics extends ChangeNotifier {
  /// [clock] is this device's, and [every] how often the app says it's in
  /// use, counts again whoever still uses it, and tries again what couldn't
  /// be sent.
  Analytics(this._client, {required this.asks, this._clock = DateTime.now, this._every = const Duration(minutes: 1)});

  final AnalyticsClient? _client;
  final DateTime Function() _clock;
  final Duration _every;

  /// Whether to ask before counting, rather than after.
  final bool asks;

  /// What plays now, if anything.
  Playing? Function() playing = () => null;

  final _http = http.Client();
  final _life = CancellationToken();
  late final PublicApiClient _api = PublicApiClient(baseUri: _client!.url, send: _call, responseError: _refusal);
  Timer? _minutes;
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

  /// The server's clock less this device's, as its last answer said; zero
  /// while that's within [_offClock].
  var _skew = Duration.zero;
  var _toldClock = false;

  /// What was counted on the day, so it counts once.
  var _today = 0;
  var _opened = false;
  var _synced = false;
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
    _minutes = Timer.periodic(_every, (_) => _minute());
    onPageShown(cameToFront);
    await _know();
  }

  /// Counts for a job with no window (schedule.dart), without a clock of its
  /// own: what a previous run left waiting goes now, and [finish] sends what
  /// the job counted.
  Future<void> startJob() => _know();

  /// Sends what waits, or keeps it for the next run, as a job ends.
  Future<void> finish() async {
    if (!available) return;
    await _catchUp();
    await _keeping;
  }

  /// Whoever still has the app in front, or something playing, on a day that
  /// hasn't counted them yet, as one that began since, is counted.
  void _minute() {
    _seen();
    played();
    _sayOnline();
    unawaited(_catchUp());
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
      _countEarly();
      return;
    }
    notifyListeners();
    _seen();
    played();
    _countEarly();
    unawaited(_catchUp());
    unawaited(_joinSite());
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
    if (yes) {
      // A new install's day starts now, not once it's kept: what's counted
      // meanwhile is its.
      _today = 0;
    } else {
      _waiting.clear();
    }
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
      _seen();
      played();
      unawaited(_joinSite());
    } else {
      await _keepWaiting();
    }
    unawaited(_catchUp());
    return true;
  }

  Future<void>? _joiningSite;

  /// In a browser, tells listenjar.com this install, once (apps/web's
  /// routes/j.ts), with the browser's cookies there: the website joins it to
  /// this browser's visits, if it counts them. Only the install goes; the
  /// joining is the website's. What doesn't get through goes at the next start.
  Future<void> _joinSite() => _joiningSite ??= () async {
    final install = this.install;
    if (!kIsWeb || install == null) return;
    try {
      if (await readKept(_siteKey, secret: false) == install) return;
      if (!await postWithCookies(currentConfig().web.replace(path: '/j'), install)) return;
      if (this.install == install) await keep(_siteKey, install, secret: false);
    } catch (e) {
      _log.info('Couldn’t tell the website this install', e);
    }
  }().whenComplete(() => _joiningSite = null);

  /// The app is in front of the listener, or no longer. A browser's tab
  /// opened behind others says it's in front before it's ever been seen.
  void cameToFront() {
    if (pageHidden) return;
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
    opened();
    _sayOnline();
  }

  /// The app is in front of the listener, if only for a moment, as its tray
  /// menu (tray.dart): opened, if it hasn't been today.
  void opened() {
    if (install == null) return;
    _newDay();
    if (_opened) return;
    _opened = true;
    _count('app_opened');
  }

  /// An episode went into one of the listener's RSS feeds from here, in front
  /// or not (sync.dart): counted, if one hasn't today.
  void synced() {
    if (install == null) return;
    _newDay();
    if (_synced) return;
    _synced = true;
    _count('episode_synced');
  }

  /// Counts what plays now, if it hasn't yet today, as no more than what kind
  /// it is.
  void played() {
    if (install == null) return;
    final now = playing();
    if (now == null) return;
    _newDay();
    if (!_played.add(now.episode)) return;
    _count('episode_played', {'kind': now.youtube ? 'youtube' : 'podcast', 'downloaded': now.downloaded});
    _sayOnline();
  }

  /// The plans sheet opened, [from] one of PlansFrom's places, on [plan] at
  /// [price], its lookup key.
  void plansOpened({required String from, required String plan, required String price}) =>
    _plans('plans_opened', from, plan, price);

  /// The plans sheet asks whoever picked [plan] to sign in first.
  void planSignInShown({required String from, required String plan, required String price}) =>
    _plans('plan_sign_in_shown', from, plan, price);

  void _plans(String name, String from, String plan, String price) {
    void count() => _count(name, {'from': from, 'plan': plan, 'price': price});
    if (install != null) return count();
    // The link the app starts with opens them before a kept answer is read.
    if (available && _answer == null && !(_known && asks)) _early.add(count);
  }

  /// The listener turned a show's notifications on, [from] one of NotifyFrom's
  /// places.
  void notificationsTurnedOn({required String from}) {
    if (install != null) _count('notifications_turned_on', {'from': from});
  }

  /// What the answer, once it's known, counts or drops: where the law wants it
  /// asked, whoever hasn't answered isn't counted.
  final _early = <void Function()>[];

  void _countEarly() {
    final early = [..._early];
    _early.clear();
    if (install == null) return;
    for (final count in early) {
      count();
    }
  }

  void _newDay() {
    final today = _now().millisecondsSinceEpoch ~/ _day;
    if (today == _today) return;
    _today = today;
    _opened = _synced = false;
    _played.clear();
  }

  void _count(String name, [Map<String, Object?>? properties]) {
    _waiting.add(NewEvent(
      id: _uuid(_random(), version: 4),
      name: name,
      time: _clock().toUtc().toIso8601String(),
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
    // What's counted at once goes at once.
    scheduleMicrotask(() => unawaited(_catchUp()));
  }

  void _sayOnline() {
    final install = this.install;
    if (install == null || !_inFront && playing() == null) return;
    final now = _clock();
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
        await _send(some);
        _waiting.removeWhere(some.contains);
        await _keepWaiting();
      }
    } on CancelledException {
      // Over, or too slow: the next minute's.
    } catch (e) {
      _log.info('Couldn’t send what was counted; it waits', e);
    }
  }

  /// Sends [events], or throws for them all to wait. Ones refused for what
  /// they are go again in halves, until each refused one is alone and is
  /// dropped. Ones dropped when this very answer showed this device's clock
  /// is off go again, by the server's; others dropped are reported, unless
  /// every one sent was.
  Future<void> _send(List<NewEvent> events, {bool again = false}) async {
    final skew = _skew;
    final Stored stored;
    try {
      stored = await _api
        .sendEvents(body: NewEvents(events: [for (final event in events) _onServerClock(event, skew)]))
        .asCancellable(_timeout());
    } on AnalyticsRefused catch (e) {
      if (e.status == HttpStatus.tooManyRequests || e.status >= HttpStatus.internalServerError) rethrow;
      if (e.status != HttpStatus.badRequest && e.status != HttpStatus.requestEntityTooLarge) {
        // This build's client, not its events: they wait for it to be let in.
        _log.warning('Events refused', e);
        rethrow;
      }
      if (events.length == 1) {
        _log.warning('An event refused, and dropped', AnalyticsRefused(e.status, e.why, event: events.single.name));
        return;
      }
      final half = events.length ~/ 2;
      await _send(events.sublist(0, half));
      await _send(events.sublist(half));
      return;
    }
    if (stored.dropped == 0) return;
    if (!again && (_skew - skew).abs() >= _offClock) return _send(events, again: true);
    // All of them: duckfunnel leaves out whatever a device it takes for an
    // app reviewer's or a bot's sends, on purpose, as for Apple's review.
    final level = stored.dropped == events.length ? Level.INFO : Level.WARNING;
    _log.log(level, 'Events dropped', AnalyticsDropped(stored.dropped));
  }

  /// [event] as the server's clock stamps it: [skew] from this device's, and
  /// never past its now, as one stamped before this device's clock went
  /// back would be. Logged once, if that's a clock that's off, which is the
  /// device's own and put right here.
  NewEvent _onServerClock(NewEvent event, Duration skew) {
    final at = DateTime.tryParse(event.time ?? '');
    if (at == null) return event;
    final now = _clock().add(skew);
    final on = at.add(skew).isAfter(now) ? now.toUtc() : at.add(skew);
    if (on.isAtSameMomentAs(at)) return event;
    final by = on.difference(at);
    if (!_toldClock && by.abs() >= _offClock) {
      _toldClock = true;
      _log.info('Events go by the server’s clock', ClockOff(by));
    }
    return NewEvent.fromJson({...event.toJson(), 'time': on.toIso8601String()});
  }

  late final _credentials = 'Basic ${base64.encode(utf8.encode('${_client!.id}:${_client.secret}'))}';

  /// Asks duckfunnel, and reads its clock in the answer.
  Future<http.StreamedResponse> _call(http.BaseRequest request) async {
    request.headers['Authorization'] = _credentials;
    final asked = _clock();
    final response = await _http.send(request);
    _heardClock(response.headers['date'], asked, _clock());
    return response;
  }

  /// The server's clock against this one's, by what it said between [asked]
  /// and [heard]. A browser isn't shown it.
  void _heardClock(String? date, DateTime asked, DateTime heard) {
    if (date == null) return;
    final DateTime said;
    try {
      said = HttpDate.parse(date);
    } on HttpException {
      return;
    }
    final skew = said.difference(asked.add(heard.difference(asked) ~/ 2));
    _skew = skew.abs() < _offClock ? Duration.zero : skew;
  }

  /// The server's now, as best this device knows it: what a day is counted by.
  DateTime _now() => _clock().add(_skew);

  Future<Exception> _refusal(http.StreamedResponse response) async {
    String? why;
    try {
      why = Refusal.fromJson(jsonDecode(await response.stream.bytesToString())).error;
    } on Object {
      // It says no more than its status.
    }
    return AnalyticsRefused(response.statusCode, why);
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
    _minutes?.cancel();
    _life.cancel();
    _http.close();
    super.dispose();
  }
}

Future<File> _waitingFile() async => File('${(await getApplicationSupportDirectory()).path}/analytics-events.json');

/// What duckfunnel refused: its status and, for one [event], its name; why,
/// as it says. Never who it was of, or what they played.
final class AnalyticsRefused implements Exception {
  const AnalyticsRefused(this.status, this.why, {this.event});
  final int status;
  final String? why;
  final String? event;

  @override
  String toString() => '${event ?? 'Events'} refused with HTTP $status${why == null ? '' : ': $why'}';
}

/// Events duckfunnel took and didn't keep: a bot's or an app store
/// reviewer's, or ones stamped far from its clock.
final class AnalyticsDropped implements Exception {
  const AnalyticsDropped(this.count);
  final int count;

  @override
  String toString() => 'Dropped $count events';
}

/// This device's clock is off from the server's: its events were moved [by]
/// this much.
final class ClockOff implements Exception {
  const ClockOff(this.by);
  final Duration by;

  @override
  String toString() => 'The clock is ${by.inMinutes.abs()} minutes ${by.isNegative ? 'ahead' : 'behind'}';
}

String _encodeAnswer(_Answer answer) => jsonEncode({'install': answer.install, 'forgetting': answer.forgetting});

_Answer _decodeAnswer(String kept) {
  final {'install': install as String?, 'forgetting': forgetting as String?} = jsonDecode(kept) as Map<String, Object?>;
  return (install: install, forgetting: forgetting);
}

/// The system the app is built for; in a browser, none of them: duckfunnel
/// reads it from the browser's User-Agent instead.
final _os = System.values.where((s) => s.name == Platform.operatingSystem).firstOrNull;

/// A phone's screen is narrower than this, in logical pixels, as Android has
/// it. Apple's widest phone is an iPhone Duo open, 669, and its narrowest iPad
/// a mini, 744.
final _phoneWidth = Platform.isIOS ? 700 : 600;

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
