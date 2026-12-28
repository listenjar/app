// A browser has no files, no sockets and no SQLite. This puts each under the
// app before it starts, so the rest of it runs as it does installed:
// dart:io's files over IndexedDB (web/files.dart), its HttpClient over the
// browser's fetch (web/http.dart), path_provider's directories in those
// files, and SQLite's WebAssembly build (db_web.dart), which one tab at a
// time has.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'config.dart';
import 'db.dart';
import 'kept.dart';
import 'signin.dart' show loadToken;
import 'web/files.dart';
import 'web/http.dart';
import 'web/human.dart';
import 'web/opfs.dart' show takeOver;
import 'web/stream_host.dart';
import 'human_check.dart';
import 'web/tunnel.dart';
import 'youtube.dart' show YouTubeService;

Future<void> preparePlatform() async {
  // The databases first: a tab whose other tab has them goes no further
  // until it may (web/opfs.dart).
  while (!await prepareDatabases()) {
    await _openElsewhere();
    await takeOver();
  }
  IOOverrides.global = await BrowserFiles.open();
  HttpOverrides.global = BrowserHttp();
  PathProviderPlatform.instance = _Paths();
  tunnelPass = _tunnelPass;
  tunnelOpen = () => tunnel();
  // With no pass to be had unasked, YouTube waits until somebody wants it.
  YouTubeService.mayWarmUp = () async => !_takesPass || await _tunnelPass(check: false) != null;
  // The service worker keeps the app for when there's no network, and plays
  // what the app fetches: registered now, so it has the page by then.
  unawaited(readyStreams().catchError((Object _) {}));
}

/// Says the app is open in another tab (index.html's `listenjarElsewhere`),
/// until the person would rather use it in this one.
Future<void> _openElsewhere() async {
  if (!globalContext.has('listenjarElsewhere')) return;
  await globalContext.callMethod<JSPromise<JSAny?>>('listenjarElsewhere'.toJS).toDart;
}

final class _Paths extends PathProviderPlatform {
  @override
  Future<String?> getApplicationSupportPath() async => '/support';
  @override
  Future<String?> getApplicationCachePath() async => '/cache';
  @override
  Future<String?> getApplicationDocumentsPath() async => '/documents';
  @override
  Future<String?> getTemporaryPath() async => temporary;
  @override
  Future<String?> getDownloadsPath() async => null;
}

/// A pass for the backend's tunnel (apps/backend's tunnel.ts): the session's,
/// when there is one, else for Cloudflare's word that a person is here. Kept
/// for the two weeks it lasts, so a person is asked once a fortnight, not on
/// every visit.
/// The dev backend asks for none. Without [check], null rather than
/// Cloudflare's check, which may show its box.
Future<TunnelPass?> _tunnelPass({bool check = true}) async {
  final api = currentConfig().api;
  if (!_takesPass) return null;
  if (_passOf(await readKept(_passKey)) case final kept? when kept.expiresAt.difference(DateTime.now()) > passSpare) {
    return kept;
  }
  Future<http.Response> ask({String? session, String? human}) => http.post(
    api.resolve('/tunnel/passes'),
    headers: {'content-type': 'application/json', 'authorization': ?switch (session) {
      final token? => 'Bearer $token',
      null => null,
    }},
    body: jsonEncode({'turnstileToken': ?human}),
  );
  final session = await loadToken();
  var answer = session == null ? null : await ask(session: session);
  if (answer?.statusCode != HttpStatus.created) {
    if (!check) return null;
    // Not again so soon after it failed: every request would show the check.
    if (_checkFailed case final at? when DateTime.now().difference(at) < _checkPause) throw const HumanCheckFailed();
    // Over before a YouTube search or page gives up (30 seconds), so one
    // nobody answers fails as the check, with the way past it.
    final human = await humanToken(timeout: _checkWait);
    if (human == null) {
      _checkFailed = DateTime.now();
      throw const HumanCheckFailed();
    }
    _checkFailed = null;
    answer = await ask(human: human);
  }
  if (answer!.statusCode != HttpStatus.created) throw SocketException('The tunnel refused a pass (HTTP ${answer.statusCode})');
  final pass = _passOf(answer.body);
  if (pass == null) throw SocketException('The tunnel gave a pass that doesn’t read: ${answer.body}');
  await keep(_passKey, answer.body);
  return pass;
}

/// Whether the tunnel is asked for with a pass: as app.listenjar.com does, and
/// the browser tests' build, whose backend is on this computer
/// (`--dart-define=LISTENJAR_TUNNEL_PASS=true`).
bool get _takesPass => currentConfig().api.isScheme('https') || const bool.fromEnvironment('LISTENJAR_TUNNEL_PASS');

const _passKey = 'tunnel-pass';

/// When Cloudflare last couldn't say a person is here, for [_checkPause].
DateTime? _checkFailed;
const _checkPause = Duration(minutes: 1);
const _checkWait = Duration(seconds: 20);

/// The pass in what `POST /tunnel/passes` answered; null if that doesn't
/// read as one.
TunnelPass? _passOf(String? answer) {
  if (answer == null) return null;
  try {
    if (jsonDecode(answer) case {'pass': final String pass, 'expiresAt': final String at}) {
      if (DateTime.tryParse(at) case final expiresAt?) return (pass: pass, expiresAt: expiresAt);
    }
  } on FormatException {
    return null;
  }
  return null;
}
