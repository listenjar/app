// What the system credential store keeps for the app: the sign-in's token and
// user (signin.dart), and whether its use may be counted (analytics.dart).
//
// Debug builds use files in the app's support directory instead: each rebuild
// is signed afresh, so the Keychain would ask for the login password on every
// run to hand an item to the "new" app.
//
// A Linux desktop without a credential store keeps its secrets in files there
// too, which only the listener's own user can read: the sign-in would fail
// otherwise.
import 'dart:io' hide Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'log.dart';
import 'os.dart';

final _log = Logger('kept');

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
  if (_stored(secret)) {
    if (!Platform.isLinux) return _storage.read(key: key);
    try {
      if (await _storage.read(key: key) case final kept?) return kept;
    } on PlatformException catch (e) {
      _log.info('No credential store to read: $e');
    }
  }
  final file = await _file(key);
  return await file.exists() ? file.readAsString() : null;
}

Future<void> keep(String key, String value, {bool secret = true}) async {
  var private = false;
  if (_stored(secret)) {
    if (!Platform.isLinux) return _storage.write(key: key, value: value);
    try {
      await _storage.write(key: key, value: value);
      return await _deleteFile(key);
    } on PlatformException catch (e) {
      _log.info('No credential store to keep it in: $e');
      private = true;
    }
  }
  final file = await _file(key);
  await file.parent.create(recursive: true);
  if (private) {
    // Before there's anything in it to read.
    await file.create();
    final changed = await Process.run('chmod', ['600', file.path]);
    if (changed.exitCode != 0) throw FileSystemException('Can’t make it private: ${changed.stderr}');
  }
  await file.writeAsString(value, flush: true);
}

Future<void> forgetKept(String key) async {
  if (!kDebugMode) {
    if (!Platform.isLinux) return _storage.delete(key: key);
    try {
      await _storage.delete(key: key);
    } on PlatformException catch (e) {
      _log.info('No credential store to forget it in: $e');
    }
  }
  await _deleteFile(key);
}

Future<void> _deleteFile(String key) async {
  final file = await _file(key);
  if (await file.exists()) await file.delete();
}
