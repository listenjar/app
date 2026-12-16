// An iPhone or a Mac that has yet to check that listenjar.com vouches for the
// app refuses its passkeys for a few seconds: the app asks again by itself,
// and says what to do once that isn't enough.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/signin.dart' show NoPasskey, PasskeysNotReady;
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:passkeys_platform_interface/passkeys_platform_interface.dart';
import 'package:passkeys_platform_interface/types/types.dart';

import 'harness/harness.dart';

const _words =
  'The operation couldn’t be completed. Unable to verify webcredentials association of '
  'TEAM.com.listenjar.desktop with domain listenjar.com. Please try again in a few seconds.';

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
  'passkeys the system has yet to check are asked for again, then explained',
  (ui) async {
    final apple = _Apple();
    PasskeysPlatform.instance = apple;
    final unverified = PlatformException(code: 'failed', message: _words, details: 'ASAuthorizationErrorDomain 1004: $_words');
    final account = ui.services.account;
    final warned = <LogRecord>[];
    final logs = Logger.root.onRecord.listen((r) {
      if (r.loggerName == 'passkeys') warned.add(r);
    });
    addTearDown(logs.cancel);

    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => find.byType(TextField).hitTestable().evaluate().length == 2);

    // Checked by the time it's asked again: what it says then is the answer.
    apple.answers.addAll([unverified, PlatformException(code: 'no-credentials-available')]);
    var asked = account.signInWithPasskey();
    await ui.until('the second answer', () => account.authError != null);
    await asked;
    expect(account.authError, isA<NoPasskey>());
    expect(warned, isEmpty);

    apple.answers.addAll([unverified, unverified, unverified]);
    asked = account.signInWithPasskey();
    await ui.until('giving up', () => account.authError != null);
    await asked;
    expect(account.authError, isA<PasskeysNotReady>());
    expect(apple.answers, isEmpty);
    expect(warned.single.error, unverified);
    await ui.until('what to do', () => find.textContaining('Passkeys aren’t ready yet').evaluate().isNotEmpty);
  },
);
