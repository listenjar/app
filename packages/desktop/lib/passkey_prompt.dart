// The platform's own passkey prompt, for listenjar.com's passkeys
// (package:passkeys' platform halves): macOS and iOS with the app's
// Associated Domain, Android's Credential Manager and Windows Hello. Linux
// has none. In a browser, WebAuthn stands in (passkey_prompt_web.dart).
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';
import 'package:passkeys_platform_interface/passkeys_platform_interface.dart';
import 'package:passkeys_platform_interface/types/types.dart';

import 'backend/api.dart';
import 'os.dart';
import 'signin.dart';

final _log = Logger('passkeys');

/// Whether this device has a passkey prompt the app can use. iOS has one at
/// the app's minimum (iOS 18). Android has Credential Manager's from 9 (API
/// 28), above the app's 7.0 (API 24): the plugin says which this is. macOS has
/// one from 13.5, above the app's 13.0: below it the runner registers no plugin
/// (macos/Runner/AppDelegate.swift), so asking throws. On all three it serves
/// only listenjar.com, and only to a build listenjar.com vouches for
/// (/.well-known/apple-app-site-association, assetlinks.json): a debug build
/// signs in to localhost, which none of them will. Windows needs Windows
/// Hello's WebAuthn.
Future<bool> passkeyPromptAvailable() async {
  if (Platform.isLinux) return false;
  if (kDebugMode && !Platform.isWindows) return false;
  if (Platform.isIOS) return true;
  try {
    return (await PasskeysPlatform.instance.getAvailability()).hasPasskeySupport;
  } on PlatformException {
    return false;
  }
}

/// What to call a passkey made here, when its authenticator doesn't name its
/// provider.
String get passkeyName {
  if (Platform.isMacOS) return 'Listenjar on Mac';
  if (Platform.isIOS) return 'Listenjar on iOS';
  if (Platform.isAndroid) return 'Listenjar on Android';
  if (Platform.isWindows) return 'Listenjar on Windows';
  return 'Listenjar';
}

/// The domain of the errors of Apple's prompt.
const _apple = 'com.apple.AuthenticationServices.AuthorizationError';

/// Whether Apple's prompt failed with nothing to say: its description is
/// Foundation's stand-in, "The operation couldn’t be completed.
/// (com.apple.AuthenticationServices.AuthorizationError error 1004.)", which
/// names the domain only for an error with no words of its own, and its
/// details (packages/passkeys_darwin's `told`) add none either. An iPhone with
/// no passkey for listenjar.com offers another device's passkey, through a QR
/// code, or a security key; when that doesn't work, this is all it says. Every
/// fault of ours says what it is.
bool _bare(PlatformException e) => '${e.message}'.contains(_apple) && e.details == '$_apple 1004: ${e.message}';

/// What the prompt's refusal means.
Object _refusal(PlatformException e) => switch (e.code) {
  // A build signed without its provisioning profile (tool/sign-macos.sh)
  // has no application identifier to match the Associated Domain to.
  'failed' when e.message?.contains('application identifier') ?? false => const PasskeysUnavailable(),
  'failed' when _bare(e) => const NoPasskey(),
  'cancelled' || 'user-cancelled' => const CancelledException(),
  'android-no-credential' || 'no-credentials-available' || 'not-found' => const NoPasskey(),
  'exclude-credentials-match' => const PasskeyExists(),
  'domain-not-associated' ||
  'deviceNotSupported' ||
  'android-passkey-unsupported' ||
  'android-no-create-option' ||
  'not-supported' => const PasskeysUnavailable(),
  _ => e,
};

/// Whether Apple's system has yet to check that listenjar.com vouches for the
/// app: "Unable to verify webcredentials association of … with domain
/// listenjar.com. Please try again in a few seconds." It says so before it
/// shows anything.
bool _unverified(PlatformException e) => e.code == 'failed' && '${e.message} ${e.details}'.contains('webcredentials association');

/// How long after each such answer to ask again.
const _askAgain = [Duration(seconds: 2), Duration(seconds: 4)];

Future<T> _prompt<T>(Future<T> Function(PasskeysPlatform) ask, CancellationToken token) async {
  final platform = PasskeysPlatform.instance;
  for (var asked = 0; ; asked++) {
    try {
      return await ask(platform).asCancellable(token, onCancel: () => unawaited(platform.cancelCurrentAuthenticatorOperation()));
    } on PlatformException catch (e, stack) {
      if (!_unverified(e)) throw _refusal(e);
      if (asked == _askAgain.length) {
        _log.warning('listenjar.com still unverified', e, stack);
        throw const PasskeysNotReady();
      }
    }
    await Future<void>.delayed(_askAgain[asked]).asCancellable(token);
  }
}

/// A passkey's answer to listenjar.com's sign-in [options], as
/// AuthenticationResponseJSON, or the [SignInRefused] the prompt's refusal
/// means.
Future<WebAuthnJson> passkeyAnswer(WebAuthnJson options, CancellationToken token) async {
  final answer = await _prompt(
    (platform) => platform.authenticate(AuthenticateRequestType.fromJson(
      Map<String, dynamic>.of(options),
      preferImmediatelyAvailableCredentials: false,
    )),
    token,
  );
  return {
    'id': answer.id,
    'rawId': answer.rawId,
    'type': 'public-key',
    'response': {
      'clientDataJSON': answer.clientDataJSON,
      'authenticatorData': answer.authenticatorData,
      'signature': answer.signature,
      if (answer.userHandle.isNotEmpty) 'userHandle': answer.userHandle,
    },
    'clientExtensionResults': <String, Object?>{},
  };
}

/// A passkey the platform makes for listenjar.com's registration [options],
/// as RegistrationResponseJSON; [PasskeyExists] when this device already has
/// one of the account's.
Future<WebAuthnJson> newPasskey(WebAuthnJson options, CancellationToken token) async {
  final made = await _prompt((platform) => platform.register(RegisterRequestType.fromJson(Map<String, dynamic>.of(options))), token);
  return made.toJson();
}
