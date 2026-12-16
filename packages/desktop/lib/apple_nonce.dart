// What Sign in with Apple's sheet and page share (signin.dart): the nonce
// only the app knows, whose SHA-256 Apple puts in the identity token, and the
// name Apple sends the first time.
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// A random 256-bit token, base64url without padding.
String randomToken() {
  final random = Random.secure();
  return base64Url.encode([for (var i = 0; i < 32; i++) random.nextInt(256)]).replaceAll('=', '');
}

/// A new nonce, which the app keeps until it trades Apple's answer.
String appleNonce() => randomToken();

/// What Apple is shown of [nonce]: its SHA-256 in lowercase hex, as the API
/// checks it.
String hashNonce(String nonce) => sha256.convert(utf8.encode(nonce)).toString();

/// The name in Apple's `user` JSON (`{"name":{"firstName","lastName"}}`),
/// which its page sends the first time someone signs in; null without one.
String? appleName(String? user) {
  if (user == null) return null;
  try {
    if (jsonDecode(user) case {'name': final Map<String, Object?> name}) {
      final full = [name['firstName'], name['lastName']].whereType<String>().map((part) => part.trim()).where((part) => part.isNotEmpty).join(' ');
      if (full.isNotEmpty) return full;
    }
  } on FormatException {
    // Not JSON: no name.
  }
  return null;
}
