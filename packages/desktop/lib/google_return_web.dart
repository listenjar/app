// Google's page in a browser, where the app is the page and has no loopback
// port to wait on (signin.dart): the page itself goes to Google, for the
// "Listenjar web" client, which sends it back to the page's own address with
// `code` and `state` (or `error`) in it. The state and the PKCE verifier wait
// in sessionStorage, which only this tab reads.
import 'dart:convert';
import 'dart:math';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'package:web/web.dart' as web;

import 'backend/api.dart';

/// What the page came back from Google with: its [code], null when the
/// person chose Cancel there, the PKCE [verifier] kept for it, and whether it
/// is to [link] the Google account to whoever is signed in.
typedef GoogleReturn = ({String? code, String verifier, String redirectUri, bool link});

const _kept = 'listenjar-google';

/// What Google adds to the address it comes back to.
const _params = ['code', 'state', 'error', 'scope', 'authuser', 'hd', 'prompt', 'iss'];

/// Where Google comes back to: the app's own address, which the Google
/// client lists (`https://app.listenjar.com/`).
String get _callback => '${web.window.location.origin}/';

String _random() {
  final random = Random.secure();
  return base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]).replaceAll('=', '');
}

/// Sends the page to Google, to sign in or to [link] a Google account to
/// whoever is signed in. The page is gone before this would answer.
Future<Never> leaveForGoogle(PublicApiClient api, {required bool link, required CancellationToken token}) async {
  final verifier = _random();
  final state = _random();
  final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
  final google = await api
    .desktopGoogleAuthUrl(redirectUri: _callback, client: GoogleClient.web, state: state, codeChallenge: challenge)
    .asCancellable(token);
  web.window.sessionStorage.setItem(_kept, jsonEncode({'state': state, 'verifier': verifier, 'link': link}));
  web.window.location.assign(google.url);
  return await CancellableCompleter<Never>(token).future;
}

/// What the page came back from Google with, once: it leaves the address bar
/// and sessionStorage. Null when the page didn't: this tab started no sign-in,
/// or the address has another's state.
GoogleReturn? takeGoogleReturn() {
  final kept = web.window.sessionStorage.getItem(_kept);
  if (kept == null) return null;
  final url = Uri.parse(web.window.location.href);
  final query = url.queryParameters;
  // Still waiting: the listener came back some other way, and may yet return.
  if (!query.containsKey('state')) return null;
  final rest = {...query}..removeWhere((name, _) => _params.contains(name));
  web.window.history.replaceState(null, '', [
    url.path,
    if (rest.isNotEmpty) '?${Uri(queryParameters: rest).query}',
    if (url.hasFragment) '#${url.fragment}',
  ].join());
  web.window.sessionStorage.removeItem(_kept);
  final {'state': state as String, 'verifier': verifier as String, 'link': link as bool} = jsonDecode(kept) as Map<String, Object?>;
  if (query['state'] != state) return null;
  final code = query['code'] ?? '';
  return (code: query.containsKey('error') || code.isEmpty ? null : code, verifier: verifier, redirectUri: _callback, link: link);
}
