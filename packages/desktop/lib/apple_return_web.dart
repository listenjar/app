// Apple's page in a browser, where the app is the page and has no loopback
// port to wait on (signin.dart): the page itself goes to Apple, which posts
// the person's answer to the API, which sends the page back to its own
// address with `state` and `code`, `id_token` and, the first time, `user` (or
// `error`). The state and the nonce wait in sessionStorage, which only this
// tab reads.
import 'dart:convert';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:web/web.dart' as web;

import 'apple_nonce.dart';
import 'backend/api.dart';

/// What the page came back from Apple with: what the API trades, null when
/// the person chose Cancel there, and whether it is to [link] the Apple
/// Account to whoever is signed in.
typedef AppleReturn = ({AppleSignIn? answer, bool link});

const _kept = 'listenjar-apple';

/// What the API adds to the address it sends the page back to.
const _params = ['state', 'code', 'id_token', 'user', 'error'];

/// Where Apple's answer comes back to: the app's own address.
String get _callback => '${web.window.location.origin}/';

/// Sends the page to Apple, to sign in or to [link] an Apple Account to
/// whoever is signed in. The page is gone before this would answer.
Future<Never> leaveForApple(PublicApiClient api, {required bool link, required CancellationToken token}) async {
  final nonce = appleNonce();
  final state = randomToken();
  final apple = await api
    .desktopAppleAuthUrl(redirectUri: _callback, state: state, nonce: hashNonce(nonce))
    .asCancellable(token);
  web.window.sessionStorage.setItem(_kept, jsonEncode({'state': state, 'nonce': nonce, 'link': link}));
  web.window.location.assign(apple.url);
  return await CancellableCompleter<Never>(token).future;
}

/// What the page came back from Apple with, once: it leaves the address bar
/// and sessionStorage. Null when the page didn't: this tab started no sign-in
/// with Apple, or the address has another's state, which it leaves for Google
/// (google_return_web.dart).
AppleReturn? takeAppleReturn() {
  final kept = web.window.sessionStorage.getItem(_kept);
  if (kept == null) return null;
  final url = Uri.parse(web.window.location.href);
  final query = url.queryParameters;
  final {'state': state as String, 'nonce': nonce as String, 'link': link as bool} = jsonDecode(kept) as Map<String, Object?>;
  // Still waiting: the listener came back some other way, and may yet return.
  if (query['state'] != state) return null;
  final rest = {...query}..removeWhere((name, _) => _params.contains(name));
  web.window.history.replaceState(null, '', [
    url.path,
    if (rest.isNotEmpty) '?${Uri(queryParameters: rest).query}',
    if (url.hasFragment) '#${url.fragment}',
  ].join());
  web.window.sessionStorage.removeItem(_kept);
  final (token, code) = (query['id_token'] ?? '', query['code'] ?? '');
  if (query.containsKey('error') || token.isEmpty || code.isEmpty) return (answer: null, link: link);
  return (
    answer: AppleSignIn(identityToken: token, authorizationCode: code, nonce: nonce, name: appleName(query['user'])),
    link: link,
  );
}
