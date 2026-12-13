// What the system credential store keeps for the app: the sign-in's token and
// user (signin.dart), and whether its use may be counted (analytics.dart).
//
// Debug builds use files in the app's support directory instead: each rebuild
// is signed afresh, so the Keychain would ask for the login password on every
// run to hand an item to the "new" app.
import 'dart:io' hide Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'os.dart';

// The legacy file-based keychain on macOS needs no Keychain Sharing
// provisioning, so unsigned and ad-hoc builds can keep things too; on iOS,
// background work reads and updates the keychain after first unlock.
const _storage = FlutterSecureStorage(
  iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);

Future<File> _file(String key) async => File('${(await getApplicationSupportDirectory()).path}/$key');

/// What isn't [secret] is a file on Linux too, where not everyone has a
/// credential store; there it outlives the app as well.
bool _stored(bool secret) => !kDebugMode && (secret || !Platform.isLinux);

Future<String?> readKept(String key, {bool secret = true}) async {
  if (_stored(secret)) return _storage.read(key: key);
  final file = await _file(key);
  return await file.exists() ? file.readAsString() : null;
}

Future<void> keep(String key, String value, {bool secret = true}) async {
  if (_stored(secret)) return _storage.write(key: key, value: value);
  final file = await _file(key);
  await file.parent.create(recursive: true);
  await file.writeAsString(value, flush: true);
}

Future<void> forgetKept(String key) async {
  if (!kDebugMode) return _storage.delete(key: key);
  final file = await _file(key);
  if (await file.exists()) await file.delete();
}
