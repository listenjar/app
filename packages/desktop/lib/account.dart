// Who is signed in: the token kept in the system credential store, the
// user it belongs to, and the Listenjar API client that sends it
// (signin.dart has the ways to sign in). One per process; the window
// signs in and out through it, and Feeds (feeds.dart) follows it. No
// widgets here.
import 'dart:async';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

import 'apple_return.dart' if (dart.library.js_interop) 'apple_return_web.dart';
import 'backend/api.dart';
import 'config.dart';
import 'google_return.dart' if (dart.library.js_interop) 'google_return_web.dart';
import 'stripe_page.dart' if (dart.library.js_interop) 'stripe_page_web.dart';
import 'signin.dart' hide signInWithApple, signInWithGoogle, signInWithPasskey, signInWithPassword, signUp, requestPasswordLink;
import 'signin.dart' as auth;

final _log = Logger('account');

const callTimeout = Duration(seconds: 30);

/// The ways to sign in.
enum SignInMethod { apple, google, passkey, password }

// How this device signed in last, for the sign-in form's "Last used" mark,
// as listenjar.com's `last_sign_in` cookie does it: a plain file beside the
// app's data, since it names only the method, never who signed in. Signing
// out keeps it on purpose.
Future<File> _lastSignInFile() async => File('${(await getApplicationSupportDirectory()).path}/last-sign-in');

Future<SignInMethod?> _loadLastSignIn() async {
  try {
    final file = await _lastSignInFile();
    if (!await file.exists()) return null;
    return SignInMethod.values.asNameMap()[(await file.readAsString()).trim()];
  } catch (e) {
    _log.info('Couldn’t read how this device signed in last', e);
    return null;
  }
}

Future<void> _keepLastSignIn(SignInMethod method) async {
  try {
    final file = await _lastSignInFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(method.name, flush: true);
  } catch (e) {
    _log.info('Couldn’t keep how this device signed in', e);
  }
}

Future<void> _forgetLastSignIn() async {
  try {
    final file = await _lastSignInFile();
    if (await file.exists()) await file.delete();
  } catch (e) {
    _log.info('Couldn’t forget how this device signed in', e);
  }
}

final class Account extends ChangeNotifier {
  Account() {
    // Now, as [restore] uses both up, likely before the first frame asks.
    cameBackFromSignIn = _fromGoogle != null || _fromApple != null;
    cameBackToConnect = (_fromGoogle?.link ?? false) || (_fromApple?.link ?? false);
  }

  final _config = currentConfig();
  final _http = http.Client();
  final _life = CancellationToken();
  String? _token;

  /// The Listenjar API, as whoever is signed in.
  late final PublicApiClient api = apiClient(_config.api, _http, () => _token, install: () => install());

  /// This install, while its use is counted (analytics.dart).
  String? Function() install = () => null;

  /// Readies this device for [user], who is signing in: the library here may
  /// be another account's (main.dart). Throwing stops the sign-in.
  Future<void> Function(String user) welcome = (_) async {};

  /// What this device kept of whoever signed out goes (main.dart).
  Future<void> Function() forgetHere = () async {};

  /// Null while signed out. [restoring] covers reading the kept token at
  /// start, [signingIn] the sign-in under way and how, which its token
  /// cancels.
  User? user;
  Object? authError;
  bool restoring = true;
  ({SignInMethod method, CancellationToken token})? signingIn;

  /// How this device signed in last, signed in now or not; null before the
  /// first time.
  SignInMethod? lastSignIn;

  /// What the page came back from Apple with, in a browser, where the page
  /// itself goes there (apple_return_web.dart): [restore] finishes it. Taken
  /// before Google's, which would take Apple's state for a stale one of its
  /// own.
  AppleReturn? _fromApple = takeAppleReturn();

  /// What the page came back from Google with, in a browser, where the page
  /// itself goes there (google_return_web.dart): [restore] finishes it.
  GoogleReturn? _fromGoogle = takeGoogleReturn();

  /// Whether this start is the page's return from Google or Apple: Settings
  /// or the plans, where it left from, says how it went.
  late final bool cameBackFromSignIn;

  /// Whether that was to connect one to whoever is signed in, which Settings'
  /// sign-in methods started.
  late final bool cameBackToConnect;

  /// How connecting a Google account went when the page came back from
  /// Google for it, with what went wrong if anything did, until Settings'
  /// sign-in methods say so (sign_in_methods.dart).
  ({Object? error})? googleConnected;

  /// The same for an Apple Account.
  ({Object? error})? appleConnected;

  /// When Stripe's checkout or billing portal was last opened, until the plan
  /// changed: it may change any moment (backend_sync.dart). In a browser the
  /// page left for it and is back (stripe_page_web.dart).
  DateTime? stripeOpenedAt = takeStripeReturn();

  /// Cancelled with the account, and after [callTimeout].
  CancellationToken timeout() => _life.merge(TimeoutCancellationToken(callTimeout));

  /// Reads the token a previous run kept and asks the API whose it is,
  /// dropping it if it no longer works. When the API can't say (offline, or
  /// failing), the listener stays who they were last time, with their plan,
  /// and the API is asked again until it answers.
  Future<void> restore() async {
    restoring = true;
    notifyListeners();
    try {
      lastSignIn = await _loadLastSignIn();
      _token = await loadToken();
      if (_token != null) {
        try {
          user = await currentUser(api, timeout());
          if (user == null) {
            await _forget();
          } else {
            await keepUser(user!);
          }
        } on CancelledException {
          rethrow;
        } catch (e) {
          _log.info('Couldn’t ask the API who is signed in; going on as last time', e);
          user = await loadKeptUser();
          _retrySoon();
        }
      }
    } on CancelledException {
      if (_life.isCancelled) return;
    } catch (e) {
      authError = e;
    }
    restoring = false;
    notifyListeners();
    if (_fromGoogle case final back?) {
      _fromGoogle = null;
      await _finishGoogle(back);
    }
    if (_fromApple case final back?) {
      _fromApple = null;
      await _finishApple(back);
    }
  }

  /// Signs in with what the page came [back] from Apple with, or connects
  /// its Apple Account to whoever is signed in.
  Future<void> _finishApple(AppleReturn back) async {
    if (!back.link) return _signIn(SignInMethod.apple, (token) => appleReturnSignIn(api, back, token));
    try {
      await appleReturnConnect(api, back, timeout());
      appleConnected = (error: null);
    } on CancelledException {
      if (_life.isCancelled) return;
      appleConnected = (error: const CancelledException());
    } catch (e) {
      _log.info('Connecting Apple failed: ${e.runtimeType}');
      appleConnected = (error: e);
    }
    notifyListeners();
  }

  /// Signs in with what the page came [back] from Google with, or connects
  /// its Google account to whoever is signed in.
  Future<void> _finishGoogle(GoogleReturn back) async {
    if (!back.link) return _signIn(SignInMethod.google, (token) => googleReturnSignIn(api, back, token));
    try {
      await googleReturnConnect(api, back, timeout());
      googleConnected = (error: null);
    } on CancelledException {
      if (_life.isCancelled) return;
      googleConnected = (error: const CancelledException());
    } catch (e) {
      _log.info('Connecting Google failed: ${e.runtimeType}');
      googleConnected = (error: e);
    }
    notifyListeners();
  }

  /// Who a previous run kept, as it kept them, without asking the API: for a
  /// job with no window, which asks it only for what it has to say.
  Future<void> restoreKept() async {
    try {
      _token = await loadToken();
      user = _token == null ? null : await loadKeptUser();
    } catch (e) {
      authError = e;
    }
    restoring = false;
    notifyListeners();
  }

  /// Once [restore] knows who is signed in, and their plan; at once after.
  Future<void> restored() async {
    if (!restoring) return;
    final done = Completer<void>();
    void check() {
      if (!restoring && !done.isCompleted) done.complete();
    }

    addListener(check);
    try {
      await done.future;
    } finally {
      removeListener(check);
    }
  }

  /// While the API hasn't answered since the start, asks again, less often
  /// each time.
  Timer? _retry;
  var _retryIn = _firstRetry;
  static const _firstRetry = Duration(seconds: 5);
  static const _lastRetry = Duration(minutes: 5);

  bool get _retrying => _retry != null;

  void _stopRetrying() {
    _retry?.cancel();
    _retry = null;
    _retryIn = _firstRetry;
  }

  void _retrySoon() {
    _retry?.cancel();
    _retry = Timer(_retryIn, () => unawaited(refresh(force: true)));
    _retryIn = _retryIn * 2 > _lastRetry ? _lastRetry : _retryIn * 2;
  }

  /// Signed out here: the token was revoked or expired.
  Future<void> _forget() async {
    _stopRetrying();
    _token = null;
    user = null;
    await forgetToken();
  }

  /// Asks the API for the listener again, where nothing else does
  /// (backend_sync.dart): at most every few seconds unless [force]d; failures
  /// keep what is shown, and a token the API no longer takes signs out.
  Future<void> refresh({bool force = false}) async {
    final now = DateTime.now();
    if (_token == null || _refreshing || (!force && now.difference(_refreshed) < _refreshEvery)) return;
    _refreshing = true;
    _refreshed = now;
    final asked = _token;
    try {
      final fresh = await currentUser(api, timeout());
      if (_token != asked) return;
      _stopRetrying();
      if (fresh == null) {
        await _forget();
      } else {
        user = fresh;
        await keepUser(fresh);
      }
      notifyListeners();
    } catch (_) {
      // Shown as it was; the next refresh tries again.
      if (_retrying && _token == asked) _retrySoon();
    } finally {
      _refreshing = false;
    }
  }

  /// The listener as the API has them now, in an answer to something else
  /// (backend_sync.dart).
  void take(User fresh) {
    final was = user;
    if (was == null || was.id != fresh.id) return;
    _stopRetrying();
    if (mapEquals(was.toJson(), fresh.toJson())) return;
    user = fresh;
    unawaited(keepUser(fresh).then<void>((_) {}, onError: (Object e) => _log.info('Couldn’t keep the listener here', e)));
    notifyListeners();
  }

  static const _refreshEvery = Duration(seconds: 5);
  bool _refreshing = false;
  DateTime _refreshed = DateTime.fromMillisecondsSinceEpoch(0);

  /// Signs in with Google, opening its page in the browser with [open].
  Future<void> signInWithGoogle(Future<void> Function(Uri) open) =>
    _signIn(SignInMethod.google, (token) => auth.signInWithGoogle(api, open, token, install: install()));

  /// Signs in with Apple: its sheet on iPhone and iPad, else its page, opened
  /// in the browser with [open].
  Future<void> signInWithApple(Future<void> Function(Uri) open) =>
    _signIn(SignInMethod.apple, (token) => auth.signInWithApple(api, open, token, install: install()));

  /// Signs in with a passkey from the platform's prompt.
  Future<void> signInWithPasskey() => _signIn(SignInMethod.passkey, (token) => auth.signInWithPasskey(api, token));

  Future<void> signInWithPassword(String email, String password, {String? turnstileToken}) => _signIn(
    SignInMethod.password,
    (token) => auth.signInWithPassword(api, email, password, token, turnstileToken: turnstileToken),
  );

  /// Emails a sign-up link, with Turnstile's [turnstileToken]; false when
  /// the address or password won't do.
  Future<bool> signUp(String email, String password, String turnstileToken) =>
    auth.signUp(api, email, password, turnstileToken, timeout());

  /// Emails a link that sets the password, with Turnstile's [turnstileToken];
  /// false when the address won't do.
  Future<bool> requestPasswordLink(String email, String turnstileToken) =>
    auth.requestPasswordLink(api, email, turnstileToken, timeout());

  /// Runs one sign-in at a time and keeps the token it gets.
  Future<void> _signIn(SignInMethod method, Future<Session> Function(CancellationToken) how) async {
    if (signingIn != null) return;
    final token = CancellationToken();
    signingIn = (method: method, token: token);
    authError = null;
    notifyListeners();
    try {
      final session = await how(_life.merge(token));
      await welcome(session.user.id);
      await saveToken(session.token);
      await keepUser(session.user);
      _token = session.token;
      user = session.user;
      lastSignIn = method;
      await _keepLastSignIn(method);
    } on CancelledException {
      // Cancelled, or the account closed.
    } on SignInRefused catch (e) {
      _log.info('${method.name} sign-in refused: ${e.runtimeType}');
      authError = e;
    } catch (e, stack) {
      _log.warning('${method.name} sign-in failed', e, stack);
      authError = e;
    }
    signingIn = null;
    notifyListeners();
  }

  /// Revokes the token and forgets it, even when the API is unreachable,
  /// and what this device kept of the account ([forgetHere]).
  Future<void> signOut() async {
    final revoked = _token;
    _stopRetrying();
    user = null;
    _token = null;
    notifyListeners();
    final forgetting = forgetHere();
    try {
      await forgetToken();
      if (revoked != null) await apiClient(_config.api, _http, () => revoked).logout().asCancellable(timeout());
    } on CancelledException {
      return;
    } catch (e) {
      authError = e is ApiStatusException ? null : e;
      notifyListeners();
    } finally {
      await forgetting;
    }
  }

  /// Deleting an account removes every feed, its RSS, audio and artwork on
  /// the server, which takes longer than an ordinary call.
  static const _deleteTimeout = Duration(minutes: 3);

  /// Deletes the account on the server, with everything of it, then forgets
  /// it here as signing out does. The server's 401 means it is gone already.
  /// Throws when the server couldn't: the listener stays signed in, and
  /// asking again finishes the job.
  Future<void> deleteAccount() async {
    try {
      await api.deleteAccount().asCancellable(_life.merge(TimeoutCancellationToken(_deleteTimeout)));
    } on ApiStatusException catch (e) {
      if (e.statusCode != 401) rethrow;
    }
    _log.info('account deleted');
    user = null;
    // Nobody to welcome back.
    lastSignIn = null;
    _token = null;
    authError = null;
    notifyListeners();
    await forgetToken();
    await _forgetLastSignIn();
  }

  /// Quiet once disposed: calls in flight then finish into nothing.
  @override
  void notifyListeners() {
    if (!_life.isCancelled) super.notifyListeners();
  }

  @override
  void dispose() {
    _life.cancel();
    _retry?.cancel();
    _http.close();
    super.dispose();
  }
}
