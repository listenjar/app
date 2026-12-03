// Passkeys in a browser: WebAuthn, with the options and answers in their JSON
// forms as listenjar.com's server gives and takes them. The page is on a
// subdomain of listenjar.com, the passkeys' relying party, so they are the
// same ones the installed apps use (passkey_prompt.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:web/web.dart' as web;

import 'backend/api.dart';
import 'signin.dart';

@JS('PublicKeyCredential')
external JSObject? get _publicKeyCredential;

@JS('PublicKeyCredential.parseCreationOptionsFromJSON')
external JSFunction? get _parsesOptions;

@JS('PublicKeyCredential.parseCreationOptionsFromJSON')
external web.PublicKeyCredentialCreationOptions _creationOptions(JSAny? json);

@JS('PublicKeyCredential.parseRequestOptionsFromJSON')
external web.PublicKeyCredentialRequestOptions _requestOptions(JSAny? json);

@JS('JSON.parse')
external JSAny? _parse(String json);

@JS('JSON.stringify')
external String _stringify(JSAny? value);

/// Whether the browser has passkeys, and reads their options from JSON
/// (Chrome 129, Safari 18, Firefox 119).
Future<bool> passkeyPromptAvailable() async => _publicKeyCredential != null && _parsesOptions != null;

/// What to call a passkey made here, when its authenticator doesn't name its
/// provider.
String get passkeyName => 'Listenjar in a browser';

/// The credential the browser answers [ask] with, as its JSON; the
/// [SignInRefused] its refusal means. Cancelling [token] closes the prompt.
Future<WebAuthnJson> _credential(
  JSPromise<web.Credential?> Function(web.AbortSignal) ask,
  CancellationToken token,
) async {
  final abort = web.AbortController();
  final answered = Completer<WebAuthnJson>();
  // Settled in JavaScript's own terms: what a promise rejects with is no Dart
  // exception to catch by type.
  ask(abort.signal)._then(
    ((web.Credential? credential) {
      // JSON.stringify calls the credential's own toJSON().
      credential == null
        ? answered.completeError(const NoPasskey())
        : answered.complete(jsonDecode(_stringify(credential)) as Map<String, Object?>);
    }).toJS,
    ((JSAny? error) {
      final name = error.isA<web.DOMException>() ? (error as web.DOMException).name : null;
      answered.completeError(switch (name) {
        // The person closed the prompt, or it timed out.
        'NotAllowedError' || 'AbortError' => const CancelledException(),
        // An authenticator here already has one of the account's passkeys.
        'InvalidStateError' => const PasskeyExists(),
        'SecurityError' || 'NotSupportedError' => const PasskeysUnavailable(),
        _ => StateError('passkey prompt: ${name ?? error}'),
      });
    }).toJS,
  );
  return answered.future.asCancellable(token, onCancel: () => abort.abort());
}

extension on JSPromise<web.Credential?> {
  @JS('then')
  external void _then(JSFunction fulfilled, JSFunction rejected);
}

/// A passkey's answer to listenjar.com's sign-in [options], as
/// AuthenticationResponseJSON.
Future<WebAuthnJson> passkeyAnswer(WebAuthnJson options, CancellationToken token) => _credential(
  (signal) => web.window.navigator.credentials.get(
    web.CredentialRequestOptions(publicKey: _requestOptions(_parse(jsonEncode(options))), signal: signal),
  ),
  token,
);

/// A passkey the browser makes for listenjar.com's registration [options],
/// as RegistrationResponseJSON; [PasskeyExists] when an authenticator here
/// already has one of the account's.
Future<WebAuthnJson> newPasskey(WebAuthnJson options, CancellationToken token) => _credential(
  (signal) => web.window.navigator.credentials.create(
    web.CredentialCreationOptions(publicKey: _creationOptions(_parse(jsonEncode(options))), signal: signal),
  ),
  token,
);
