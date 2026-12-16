// Signing in, by the app itself (public.yaml): Google, Apple, an email and
// password, and passkeys. Each answers a session whose token the system
// credential store keeps.
//
// Google follows RFC 8252 (OAuth for native apps): the app listens on a
// loopback port, opens Google in the browser for the "Listenjar desktop"
// client, and Google comes back to the port with a one-time code, which the
// API trades, with the PKCE verifier only the app knows, for the app's
// token. On iOS Google's page is over the app instead (sign_in_page.dart):
// behind Safari iOS suspends the app, which then answers nobody. In a browser
// the page itself goes to Google and comes back (google_return_web.dart).
// Apple is the system's own sheet on iPhone and iPad (apple_sheet.dart).
// Everywhere else the app opens Apple's page in the browser, which posts the
// person's answer to the API, which sends the browser on to the app's
// loopback port, as Google comes back; in a browser, to the page itself
// (apple_return_web.dart). Either way Apple's answer carries the SHA-256 of a
// nonce only the app knows, which the API checks the answer against.
// Passkeys are listenjar.com's, through the platform's own prompt
// (passkey_prompt.dart), or the browser's.
//
// A signed-in listener changes their ways in here too: adding and removing
// passkeys, connecting and disconnecting Google accounts and Apple Accounts,
// and their password, which is set by an emailed link and can be removed.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

import 'apple_nonce.dart';
import 'apple_return.dart' if (dart.library.js_interop) 'apple_return_web.dart';
import 'apple_sheet.dart' if (dart.library.js_interop) 'apple_sheet_web.dart';
import 'backend/api.dart';
import 'config.dart';
import 'google_return.dart' if (dart.library.js_interop) 'google_return_web.dart';
import 'kept.dart';
import 'os.dart';
import 'passkey_prompt.dart' if (dart.library.js_interop) 'passkey_prompt_web.dart';

final _log = Logger('signin');

/// How long the app waits for the browser, or the passkey prompt.
const signInTimeout = Duration(minutes: 10);

/// The token's key in the system credential store.
const _tokenKey = 'api-token';

/// Why the API or the person said no, each with what to say about it.
sealed class SignInRefused implements Exception {
  const SignInRefused();
}

/// Cancel on Google's page.
final class AccessDenied extends SignInRefused {
  const AccessDenied();
  @override
  String toString() => 'access was not allowed in the browser';
}

/// Google refused the code, or the account has no verified email.
final class GoogleRefused extends SignInRefused {
  const GoogleRefused();
}

/// Cancel on Apple's page.
final class AppleDenied extends SignInRefused {
  const AppleDenied();
}

/// Apple's answer didn't check out, or a new Apple Account came without an
/// email.
final class AppleRefused extends SignInRefused {
  const AppleRefused();
}

/// The Apple Account already signs in to another Listenjar account.
final class AppleTaken extends SignInRefused {
  const AppleTaken();
}

/// No account with that email and password.
final class WrongPassword extends SignInRefused {
  const WrongPassword();
}

/// Several wrong passwords for the address lately: the next try takes
/// Cloudflare's word that a person makes it (turnstile.dart).
final class HumanCheckNeeded extends SignInRefused {
  const HumanCheckNeeded();
}

/// Ten wrong passwords for the address in 15 minutes.
final class TooManyPasswords extends SignInRefused {
  const TooManyPasswords();
}

/// Thirty failed sign-ins from this network in 15 minutes, any way and any
/// address: the API checks nothing more until [retryAfter] passes.
final class TooManySignIns extends SignInRefused {
  const TooManySignIns(this.retryAfter);

  /// How long until this network may try again.
  final Duration retryAfter;
}

/// The passkey belongs to no account, or its answer didn't check out.
final class UnknownPasskey extends SignInRefused {
  const UnknownPasskey();
}

/// The platform has no Listenjar passkey to offer.
final class NoPasskey extends SignInRefused {
  const NoPasskey();
}

/// The platform won't use listenjar.com's passkeys for this build: one
/// without the Associated Domain, or a development build, whose passkeys are
/// localhost's.
final class PasskeysUnavailable extends SignInRefused {
  const PasskeysUnavailable();
}

/// Apple's system has yet to check that listenjar.com vouches for the app,
/// which it does by itself soon after the app is installed or updated.
final class PasskeysNotReady extends SignInRefused {
  const PasskeysNotReady();
}

/// This device already has one of the account's passkeys, so it makes no
/// other.
final class PasskeyExists extends SignInRefused {
  const PasskeyExists();
}

/// The server didn't keep the passkey the device made: its answer didn't
/// check out.
final class PasskeyNotKept extends SignInRefused {
  const PasskeyNotKept();
}

/// The Google account already signs in to another Listenjar account.
final class GoogleTaken extends SignInRefused {
  const GoogleTaken();
}

/// It is the account's only way to sign in, so it stays.
final class LastWayIn extends SignInRefused {
  const LastWayIn();
}

/// Turnstile refused the token listenjar.com/auth/app-check gave (turnstile.dart).
final class HumanCheckRefused extends SignInRefused {
  const HumanCheckRefused();
}

/// The API's email limits held a sign-up or password link back: one a
/// minute and five a day to an address, 20 an hour from a network.
final class TooManyEmails extends SignInRefused {
  const TooManyEmails(this.retryAfter);

  /// How long until one would go.
  final Duration retryAfter;
}

/// A 429, with its `Retry-After` when it has one.
final class RetryLater extends ApiStatusException {
  const RetryLater(this.retryAfter) : super(HttpStatus.tooManyRequests);
  final Duration? retryAfter;
}

/// The API client, sending `Authorization: Bearer` while [token] has one, and
/// with it the [install] whose use is counted, if any (analytics.dart).
PublicApiClient apiClient(Uri api, http.Client client, String? Function() token, {String? Function()? install}) => PublicApiClient(
  baseUri: api,
  send: (request) {
    if (token() case final value?) {
      request.headers['Authorization'] = 'Bearer $value';
      if (install?.call() case final id?) request.headers['X-Install'] = id;
    }
    return client.send(request);
  },
  responseError: (response) async {
    if (response.statusCode != HttpStatus.tooManyRequests) return ApiStatusException(response.statusCode);
    final seconds = int.tryParse(response.headers['retry-after'] ?? '');
    return RetryLater(seconds == null ? null : Duration(seconds: seconds));
  },
);

/// The token a previous run kept, null if there is none.
Future<String?> loadToken() => readKept(_tokenKey);

Future<void> saveToken(String value) => keep(_tokenKey, value);

/// Forgets the token and who it was.
Future<void> forgetToken() async {
  await forgetKept(_tokenKey);
  await forgetKept(_userKey);
}

/// Who the kept token was when the API last said, beside it: the listener
/// and their plan, for a start while the API can't be reached.
const _userKey = 'api-user';

/// The listener the kept token was last known to be; null if none, or if
/// what was kept no longer reads.
Future<User?> loadKeptUser() async {
  final json = await readKept(_userKey);
  if (json == null) return null;
  try {
    return User.fromJson(jsonDecode(json));
  } catch (_) {
    return null;
  }
}

Future<void> keepUser(User user) => keep(_userKey, jsonEncode(user.toJson()));

/// Whose the token is: null when it no longer works.
Future<User?> currentUser(PublicApiClient api, CancellationToken token) async {
  try {
    return await api.getMe().asCancellable(token);
  } on ApiStatusException catch (e) {
    if (e.statusCode == HttpStatus.unauthorized) return null;
    rethrow;
  }
}

String _randomString() => randomToken();

/// [call]'s answer, or [refused] for the [status] it answers.
Future<T> _refusing<T>(Future<T> call, int status, SignInRefused refused) async {
  try {
    return await call;
  } on RetryLater catch (e) {
    throw TooManySignIns(e.retryAfter ?? const Duration(minutes: 15));
  } on ApiStatusException catch (e) {
    if (e.statusCode == status) throw refused;
    rethrow;
  }
}

/// Answers the browser with [answer] on a loopback port, until closed.
///
/// iOS takes the sockets of an app it suspends, the ones it listens on too,
/// and Dart hears nothing of it. That happens when the person leaves Google's
/// page for a code or a password: back in front, the app listens on the port
/// again if it has to.
Future<({int port, Future<void> Function() close})> _loopback(Future<void> Function(HttpRequest) answer) async {
  // 127.0.0.1 rather than localhost, so no resolver or IPv6 preference can
  // send the browser elsewhere (RFC 8252 section 8.3).
  Future<HttpServer> listen(int port) async =>
      (await HttpServer.bind(InternetAddress.loopbackIPv4, port))..listen((request) => unawaited(answer(request)));
  var server = await listen(0);
  final port = server.port;
  var closed = false;
  var awake = Future<void>.value();

  Future<void> wake() async {
    try {
      (await Socket.connect(InternetAddress.loopbackIPv4, port)).destroy();
      return;
    } on SocketException {
      _log.info('The app slept, and lost the port it waits for the browser on');
    }
    await server.close(force: true);
    if (closed) return;
    try {
      server = await listen(port);
    } on SocketException catch (e, stack) {
      _log.warning('Couldn’t listen for the browser again', e, stack);
    }
  }

  final lifecycle = AppLifecycleListener(onRestart: () => awake = awake.then((_) => wake()));
  return (
    port: port,
    close: () async {
      closed = true;
      lifecycle.dispose();
      await awake;
      await server.close(force: true);
    },
  );
}

/// Google's one-time code for the app, and what trades it; [web] when it
/// came to the page of the app in a browser, from Google's client for that.
typedef _GoogleCode = ({String code, String verifier, String redirectUri, bool web});

GoogleSignIn _trade(_GoogleCode google) => GoogleSignIn(
  code: google.code,
  codeVerifier: google.verifier,
  redirectUri: google.redirectUri,
  client: google.web ? GoogleClient.web : null,
);

/// listenjar.com's page for the browser Google came back to the app in
/// (apps/web's routes/auth.signed-in.tsx), which hands the listener back to the
/// app. It names this [install] while its use is counted, and the browser's
/// visits, while they are, join it: a first visit to the website and what
/// the app does after are one person's in analytics.
Uri _signedInPage(String? install) {
  final query = {'install': ?install, if (appScheme != 'listenjar') 'app': appScheme};
  return currentConfig().web.replace(path: '/auth/signed-in', queryParameters: query.isEmpty ? null : query);
}

/// Opens Google's page with [open] and waits for it to come back to the
/// app's loopback address with a code. The browser then goes on to
/// [_signedInPage], but on iOS, whose page is over the app and the app's own
/// (sign_in_page.dart): it shares nothing with Safari.
Future<_GoogleCode> _googleCode(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken token, {
  required String? install,
}) async {
  final verifier = _randomString();
  final state = _randomString();
  final challenge = base64Url.encode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');

  final code = CancellableCompleter<String>(token);
  final loopback = await _loopback((request) async {
    final query = request.uri.queryParameters;
    final response = request.response;
    if (request.method != 'GET' || request.uri.path != '/') {
      response.statusCode = HttpStatus.notFound;
    } else if (query['state'] != state) {
      response
        ..statusCode = HttpStatus.badRequest
        ..write('This sign-in is not the one the app started.');
    } else {
      final value = query['code'] ?? '';
      final denied = query['error'] != null || value.isEmpty;
      if (!denied && !Platform.isIOS) {
        response
          ..statusCode = HttpStatus.seeOther
          ..headers.set(HttpHeaders.locationHeader, '${_signedInPage(install)}');
      } else {
        response.headers.contentType = ContentType.html;
        response.write(denied
          ? _callbackPage('Not signed in', 'You chose Cancel on Google’s page, so the app isn’t signed in. Sign in again from the app.')
          : _callbackPage('Back to Listenjar', 'The app is finishing signing you in. You can close this tab.'));
      }
      if (!code.isCompleted) denied ? code.completeError(const AccessDenied()) : code.complete(value);
    }
    await response.close();
  });
  try {
    final redirectUri = 'http://127.0.0.1:${loopback.port}/';
    final google = await api
      .desktopGoogleAuthUrl(redirectUri: redirectUri, state: state, codeChallenge: challenge)
      .asCancellable(token);
    await open(Uri.parse(google.url));
    return (code: await code.future, verifier: verifier, redirectUri: redirectUri, web: false);
  } finally {
    await loopback.close();
  }
}

/// Signs in with Google: opens Google's page with [open] and waits for it to
/// come back to the app's loopback address. In a browser the page itself
/// goes there, and [googleReturnSignIn] finishes when it is back. [install]
/// is this install while its use is counted (analytics.dart).
Future<Session> signInWithGoogle(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken cancellation, {
  required String? install,
}) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  if (kIsWeb) return leaveForGoogle(api, link: false, token: token);
  final google = await _googleCode(api, open, token, install: install);
  return _refusing(api.signInWithGoogle(body: _trade(google)), HttpStatus.badRequest, const GoogleRefused()).asCancellable(token);
}

/// Signs in with what the page came [back] from Google with.
Future<Session> googleReturnSignIn(PublicApiClient api, GoogleReturn back, CancellationToken token) {
  final code = back.code;
  if (code == null) throw const AccessDenied();
  return _refusing(
    api.signInWithGoogle(body: _trade((code: code, verifier: back.verifier, redirectUri: back.redirectUri, web: true))),
    HttpStatus.badRequest,
    const GoogleRefused(),
  ).asCancellable(token);
}

/// Adds the Google account behind [google]'s code to whoever is signed in.
Future<void> _link(PublicApiClient api, _GoogleCode google, CancellationToken token) async {
  try {
    await api.linkGoogle(body: _trade(google)).asCancellable(token);
  } on ApiStatusException catch (e) {
    throw switch (e.statusCode) {
      HttpStatus.badRequest => const GoogleRefused(),
      HttpStatus.conflict => const GoogleTaken(),
      _ => e,
    };
  }
}

/// Connects a Google account to whoever is signed in, as [signInWithGoogle]
/// reaches Google: it signs them in from then on. [GoogleTaken] when it
/// already signs in to another account. [install] as for [signInWithGoogle].
Future<void> connectGoogle(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken cancellation, {
  required String? install,
}) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  if (kIsWeb) await leaveForGoogle(api, link: true, token: token);
  await _link(api, await _googleCode(api, open, token, install: install), token);
}

/// Connects the Google account the page came [back] from Google with.
Future<void> googleReturnConnect(PublicApiClient api, GoogleReturn back, CancellationToken token) {
  final code = back.code;
  if (code == null) throw const AccessDenied();
  return _link(api, (code: code, verifier: back.verifier, redirectUri: back.redirectUri, web: true), token);
}

/// Apple's answer for the app: the iPhone's and iPad's sheet, or Apple's page,
/// opened with [open], back at the app's loopback address. The browser then
/// goes on to [_signedInPage], as after Google's. Closing the sheet cancels
/// as the app's own Cancel does.
Future<AppleSignIn> _appleAnswer(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken token, {
  required String? install,
}) async {
  final nonce = appleNonce();
  if (Platform.isIOS) {
    try {
      final answer = await appleSheet(hashNonce(nonce), token);
      if (answer == null) throw const CancelledException();
      return AppleSignIn(
        identityToken: answer.identityToken,
        authorizationCode: answer.authorizationCode,
        nonce: nonce,
        name: answer.name,
      );
    } on AppleSheetFailed {
      throw const AppleRefused();
    }
  }

  final state = _randomString();
  final answer = CancellableCompleter<AppleSignIn>(token);
  final loopback = await _loopback((request) async {
    final query = request.uri.queryParameters;
    final response = request.response;
    if (request.method != 'GET' || request.uri.path != '/') {
      response.statusCode = HttpStatus.notFound;
    } else if (query['state'] != state) {
      response
        ..statusCode = HttpStatus.badRequest
        ..write('This sign-in is not the one the app started.');
    } else {
      final (identityToken, code) = (query['id_token'] ?? '', query['code'] ?? '');
      final denied = query['error'] != null || identityToken.isEmpty || code.isEmpty;
      if (denied) {
        response.headers.contentType = ContentType.html;
        response.write(_callbackPage('Not signed in', 'You chose Cancel on Apple’s page, so the app isn’t signed in. Sign in again from the app.'));
      } else {
        response
          ..statusCode = HttpStatus.seeOther
          ..headers.set(HttpHeaders.locationHeader, '${_signedInPage(install)}');
      }
      if (!answer.isCompleted) {
        denied
          ? answer.completeError(const AppleDenied())
          : answer.complete(AppleSignIn(
              identityToken: identityToken,
              authorizationCode: code,
              nonce: nonce,
              name: appleName(query['user']),
            ));
      }
    }
    await response.close();
  });
  try {
    final apple = await api
      .desktopAppleAuthUrl(redirectUri: 'http://127.0.0.1:${loopback.port}/', state: state, nonce: hashNonce(nonce))
      .asCancellable(token);
    await open(Uri.parse(apple.url));
    return await answer.future;
  } finally {
    await loopback.close();
  }
}

/// Signs in with Apple: its sheet on iPhone and iPad, else its page, opened
/// with [open], in the browser. In a browser the page itself goes there, and
/// [appleReturnSignIn] finishes when it is back. [install] as for
/// [signInWithGoogle].
Future<Session> signInWithApple(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken cancellation, {
  required String? install,
}) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  if (kIsWeb) return leaveForApple(api, link: false, token: token);
  final apple = await _appleAnswer(api, open, token, install: install);
  return _refusing(api.signInWithApple(body: apple), HttpStatus.badRequest, const AppleRefused()).asCancellable(token);
}

/// Signs in with what the page came [back] from Apple with.
Future<Session> appleReturnSignIn(PublicApiClient api, AppleReturn back, CancellationToken token) {
  final answer = back.answer;
  if (answer == null) throw const AppleDenied();
  return _refusing(api.signInWithApple(body: answer), HttpStatus.badRequest, const AppleRefused()).asCancellable(token);
}

/// Adds the Apple Account behind [apple] to whoever is signed in.
Future<void> _linkApple(PublicApiClient api, AppleSignIn apple, CancellationToken token) async {
  try {
    await api.linkApple(body: apple).asCancellable(token);
  } on ApiStatusException catch (e) {
    throw switch (e.statusCode) {
      HttpStatus.badRequest => const AppleRefused(),
      HttpStatus.conflict => const AppleTaken(),
      _ => e,
    };
  }
}

/// Connects an Apple Account to whoever is signed in, as [signInWithApple]
/// reaches Apple: it signs them in from then on. [AppleTaken] when it already
/// signs in to another account.
Future<void> connectApple(
  PublicApiClient api,
  Future<void> Function(Uri) open,
  CancellationToken cancellation, {
  required String? install,
}) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  if (kIsWeb) await leaveForApple(api, link: true, token: token);
  await _linkApple(api, await _appleAnswer(api, open, token, install: install), token);
}

/// Connects the Apple Account the page came [back] from Apple with.
Future<void> appleReturnConnect(PublicApiClient api, AppleReturn back, CancellationToken token) {
  final answer = back.answer;
  if (answer == null) throw const AppleDenied();
  return _linkApple(api, answer, token);
}

/// [removal], or [LastWayIn] when the API keeps what it would remove.
Future<void> _removing(Future<void> removal, CancellationToken token) async {
  try {
    await removal.asCancellable(token);
  } on ApiStatusException catch (e) {
    if (e.statusCode == HttpStatus.conflict) throw const LastWayIn();
    // Gone already, from another device.
    if (e.statusCode != HttpStatus.notFound) rethrow;
  }
}

/// Each takes away a way to sign in; [LastWayIn] when it is the only one.
Future<void> disconnectGoogle(PublicApiClient api, String sub, CancellationToken token) =>
  _removing(api.unlinkGoogle(sub: sub), token);

/// Apple is told too: the Apple Account no longer lists Listenjar.
Future<void> disconnectApple(PublicApiClient api, String sub, CancellationToken token) =>
  _removing(api.unlinkApple(sub: sub), token);

Future<void> removePasskey(PublicApiClient api, String id, CancellationToken token) =>
  _removing(api.deletePasskey(id: id), token);

Future<void> removePassword(PublicApiClient api, CancellationToken token) => _removing(api.removePassword(), token);

/// Emails the signed-in listener a link that sets their password, on
/// listenjar.com; [TooManyEmails] past the email limits.
Future<void> emailPasswordLink(PublicApiClient api, CancellationToken token) async {
  try {
    await api.emailMyPasswordLink(body: const MyPasswordLinkRequest()).asCancellable(token);
  } on RetryLater catch (e) {
    throw TooManyEmails(e.retryAfter ?? const Duration(minutes: 1));
  }
}

/// Makes a passkey for whoever is signed in, in the platform's prompt, and
/// has the API keep it. [PasskeyExists] when this device has one of theirs
/// already, [PasskeyNotKept] when the API refuses what the device made.
Future<Passkey> addPasskey(PublicApiClient api, CancellationToken cancellation) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  final options = await api.passkeyRegistrationOptions().asCancellable(token);
  final made = await newPasskey(options, token);
  try {
    return await api.addPasskey(body: NewPasskey(credential: made, name: passkeyName)).asCancellable(token);
  } on ApiStatusException catch (e) {
    if (e.statusCode == HttpStatus.badRequest) throw const PasskeyNotKept();
    rethrow;
  }
}

/// Signs in with an email and password; with [turnstileToken] once the API
/// has asked for one ([HumanCheckNeeded]).
Future<Session> signInWithPassword(
  PublicApiClient api,
  String email,
  String password,
  CancellationToken token, {
  String? turnstileToken,
}) async {
  try {
    return await api
      .signInWithPassword(body: PasswordSignIn(email: email.trim(), password: password, turnstileToken: turnstileToken))
      .asCancellable(token);
  } on ApiStatusException catch (e) {
    throw switch (e) {
      // The network's budget says when; the address's own limit doesn't.
      RetryLater(retryAfter: final wait?) => TooManySignIns(wait),
      ApiStatusException(statusCode: HttpStatus.badRequest || HttpStatus.unauthorized) => const WrongPassword(),
      ApiStatusException(statusCode: HttpStatus.preconditionRequired) => const HumanCheckNeeded(),
      ApiStatusException(statusCode: HttpStatus.forbidden) => const HumanCheckRefused(),
      ApiStatusException(statusCode: HttpStatus.tooManyRequests) => const TooManyPasswords(),
      _ => e,
    };
  }
}

/// Emails [email] a link that makes its account with [password], or, when
/// it has one, a link that sets its password, once Turnstile passes
/// [turnstileToken] (turnstile.dart). False when the API refused the address
/// or the password's length; [HumanCheckRefused] when Turnstile refused the
/// token, [TooManyEmails] past the email limits.
Future<bool> signUp(PublicApiClient api, String email, String password, String turnstileToken, CancellationToken token) =>
  _accepted(api.signUp(body: SignUp(email: email.trim(), password: password, turnstileToken: turnstileToken)), token);

/// Emails [email], if it has an account, a link that sets its password, once
/// Turnstile passes [turnstileToken], answering like [signUp].
Future<bool> requestPasswordLink(PublicApiClient api, String email, String turnstileToken, CancellationToken token) =>
  _accepted(api.requestPasswordLink(body: PasswordLinkRequest(email: email.trim(), turnstileToken: turnstileToken)), token);

Future<bool> _accepted(Future<void> call, CancellationToken token) async {
  try {
    await call.asCancellable(token);
    return true;
  } on RetryLater catch (e) {
    throw TooManyEmails(e.retryAfter ?? const Duration(minutes: 1));
  } on ApiStatusException catch (e) {
    if (e.statusCode == HttpStatus.badRequest) return false;
    if (e.statusCode == HttpStatus.forbidden) throw const HumanCheckRefused();
    rethrow;
  }
}

/// Turnstile in the browser, where the app has no WebView (turnstile.dart):
/// opens listenjar.com/auth/app-check with [open], which hands its token to the
/// app's loopback address, as Google's page hands its code.
Future<String> turnstileInBrowser(Future<void> Function(Uri) open, CancellationToken cancellation) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  try {
    final back = 'http://127.0.0.1:${server.port}/';
    final passed = CancellableCompleter<String>(token);
    server.listen((request) async {
      final value = request.uri.queryParameters['token'] ?? '';
      final response = request.response;
      if (request.method != 'GET' || request.uri.path != '/' || value.isEmpty) {
        response.statusCode = HttpStatus.notFound;
      } else {
        response.headers.contentType = ContentType.html;
        response.write(_callbackPage('Back to Listenjar', 'The app is sending your sign-up link. You can close this tab.'));
        if (!passed.isCompleted) passed.complete(value);
      }
      await response.close();
    });
    await open(currentConfig().web.replace(path: '/auth/app-check', queryParameters: {'return': back}));
    return await passed.future;
  } finally {
    await server.close(force: true);
  }
}

/// Whether this device has a passkey prompt the app can use
/// (passkey_prompt.dart), or this browser passkeys.
Future<bool> passkeysAvailable() => passkeyPromptAvailable();

/// Signs in with a passkey the platform offers for listenjar.com. Cancelling
/// the prompt cancels [cancellation]'s wait as if the person pressed Cancel.
Future<Session> signInWithPasskey(PublicApiClient api, CancellationToken cancellation) async {
  final token = cancellation.merge(TimeoutCancellationToken(signInTimeout));
  final options = await api.passkeySignInOptions().asCancellable(token);
  // AuthenticationResponseJSON, as SimpleWebAuthn's server takes it.
  final answer = await passkeyAnswer(options, token);
  return _refusing(api.signInWithPasskey(body: answer), HttpStatus.unauthorized, const UnknownPasskey()).asCancellable(token);
}

/// The page the browser lands on, in listenjar.com's look (DESIGN.md): a
/// white card on paper. It hands the person back to the app
/// through [appScheme], which the runners register (Info.plist, the Android
/// manifest, the Windows registry, a Linux .desktop file) and which focuses
/// the running window; the button covers browsers that want a click first.
String _callbackPage(String title, String body) {
  const link = '$appScheme://sign-in';
  return '<!doctype html><html lang="en"><meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<meta name="color-scheme" content="light"><meta name="theme-color" content="#f5f4f0">'
    '<title>$title | Listenjar</title>'
    '<link rel="icon" href="data:image/svg+xml,${Uri.encodeComponent(_mark)}">'
    '<style>$_callbackStyle</style>'
    '<main><section>$_mark<h1>$title</h1><p>$body</p>'
    '<a class="button" href="$link">Open Listenjar'
    '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M5 12h13M13 6l6 6-6 6"/></svg></a>'
    '</section></main>'
    '<script>location.href = "$link"</script></html>';
}

/// The mark on its periwinkle tile (apps/web/src/assets/favicon.svg).
const _mark = '<svg class="mark" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 200 200" aria-hidden="true">'
  '<rect width="200" height="200" rx="44" fill="#5165EE"/>'
  '<path d="M60 96A44 44 0 0 1 104 140H144A84 84 0 0 0 60 56" fill="none" stroke="#fff" stroke-width="21" '
  'stroke-linecap="round" stroke-linejoin="round"/><circle cx="60" cy="140" r="14" fill="#fff"/></svg>';

/// The tokens of apps/web/src/styles/app.css that the page uses.
const _callbackStyle = r'''
*{box-sizing:border-box;margin:0}
body{min-height:100svh;display:grid;place-items:center;padding:24px clamp(16px,4vw,40px);
background:#f5f4f0;color:#1c1d20;-webkit-font-smoothing:antialiased;
font:16px/1.55 system-ui,-apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,"Helvetica Neue",Arial,sans-serif}
::selection{background:#e7e4fc;color:#0a0b0f}
section{width:100%;max-width:460px;background:#fff;border-radius:28px;padding:clamp(24px,4vw,36px);
box-shadow:0 12px 32px -14px rgb(23 26 56/.18)}
.mark{display:block;width:44px;height:44px;margin-bottom:22px}
h1{font-size:clamp(24px,3vw,30px);line-height:1.15;font-weight:700;letter-spacing:-.03em;text-wrap:balance}
p{margin-top:12px;color:#5b5e69}
.button{display:inline-flex;align-items:center;gap:8px;margin-top:28px;min-height:44px;padding:0 20px;
border-radius:14px;background:#5165ee;color:#fff;font-weight:600;font-size:15px;line-height:1;text-decoration:none;
box-shadow:0 10px 24px -12px rgb(81 101 238/.9);transition:background-color 150ms cubic-bezier(.16,1,.3,1)}
.button:hover{background:#4054e0}
.button:active{transform:translateY(1px)}
.button:focus-visible{outline:2px solid #5165ee;outline-offset:3px}
.button svg{width:18px;height:18px;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
''';
