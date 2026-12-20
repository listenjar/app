// What Apple's passkey prompt answers, as the listener hears it. An iPhone or
// a Mac that has yet to check that listenjar.com vouches for the app refuses
// its passkeys for a few seconds: the app asks again by itself, and says what
// to do once that isn't enough. One with no passkey here whose other ways in,
// another device's or a security key, didn't work says nothing but its
// number: the app offers the other ways to sign in, and reports nothing.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/signin.dart' show NoPasskey, PasskeysNotReady;
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passkeys_platform_interface/passkeys_platform_interface.dart';
import 'package:passkeys_platform_interface/types/types.dart';

import 'harness/harness.dart';

const _domain = 'com.apple.AuthenticationServices.AuthorizationError';

/// Apple's ASAuthorizationError.failed as packages/passkeys_darwin passes it
/// on: the error's description, then all it says in `details`.
PlatformException _failed(String words) => PlatformException(code: 'failed', message: words, details: '$_domain 1004: $words');

final _unverified = _failed(
  'The operation couldn’t be completed. Unable to verify webcredentials association of '
  'TEAM.com.listenjar.desktop with domain listenjar.com. Please try again in a few seconds.',
);

/// Foundation's words for an error that brings none of its own.
const _standIn = 'The operation couldn’t be completed. ($_domain error 1004.)';

final _bare = _failed(_standIn);

/// The same, with an error underneath.
final _beneath = PlatformException(
  code: 'failed',
  message: _standIn,
  details:
    '$_domain 1004: $_standIn < NSOSStatusErrorDomain -25308: '
    'The operation couldn’t be completed. (OSStatus error -25308 - User interaction is not allowed.)',
);

/// Apple's prompt, which answers each time it's asked with the next of [answers].
final class _Apple extends PasskeysPlatform {
  final answers = <PlatformException>[];

  @override
  Future<AuthenticateResponseType> authenticate(AuthenticateRequestType request) async => throw answers.removeAt(0);

  @override
  Future<void> cancelCurrentAuthenticatorOperation() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() => uiTest(
  'Apple’s passkey refusals are asked again, explained, or met with the other ways in',
  (ui) async {
    final apple = _Apple();
    PasskeysPlatform.instance = apple;
    final account = ui.services.account;
    // What would be reported (diagnostics.dart).
    final reported = <LogRecord>[];
    final logs = Logger.root.onRecord.listen((r) {
      if (r.error != null && r.level >= Level.WARNING && {'passkeys', 'account'}.contains(r.loggerName)) reported.add(r);
    });
    addTearDown(logs.cancel);

    Future<void> signIn(String what) async {
      final asked = account.signInWithPasskey();
      await ui.until(what, () => account.authError != null);
      await asked;
    }

    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => find.byType(TextField).hitTestable().evaluate().length == 2);

    // Checked by the time it's asked again: what it says then is the answer.
    apple.answers.addAll([_unverified, PlatformException(code: 'no-credentials-available')]);
    await signIn('the second answer');
    expect(account.authError, isA<NoPasskey>());
    expect(reported, isEmpty);

    apple.answers.addAll([_unverified, _unverified, _unverified]);
    await signIn('giving up');
    expect(account.authError, isA<PasskeysNotReady>());
    expect(apple.answers, isEmpty);
    expect(reported.single.error, _unverified);
    await ui.until('what to do', () => find.textContaining('Passkeys aren’t ready yet').evaluate().isNotEmpty);
    reported.clear();

    // No passkey on this iPhone, and the QR code or the security key it
    // offered instead didn't work.
    apple.answers.add(_bare);
    await signIn('the bare answer');
    expect(account.authError, isA<NoPasskey>());
    expect(reported, isEmpty);
    await ui.until('the other ways in', () => find.textContaining('There’s no Listenjar passkey here').evaluate().isNotEmpty);

    // One with an error underneath is a fault to look into.
    apple.answers.add(_beneath);
    await signIn('the answer with more underneath');
    expect(account.authError, _beneath);
    expect(reported.single.error, _beneath);
  },
);
