// Android's in-app updates, the APK's Sparkle: Listenjar isn't in a store, so
// it reads the manifest of its ABI's APK in listenjar/app's latest GitHub
// release (tool/release.ts publishes one APK per ABI beside its manifest, and
// makes a release the latest only once everything is up):
//
//   https://github.com/listenjar/app/releases/latest/download/manifest-android-<abi>.json
//
// once a day while automatic checks are on, or when asked. A newer build asks
// the listener (UpdatePrompt) and stays in `found` until it's installed or
// skipped, which a card on Listen Now, Library and Settings says
// (patch_notice.dart). Taken, it downloads the APK into the cache, checks its
// length and SHA-256 against the manifest, and hands it to ApkInstaller.java
// through JNI (apk_installer.g.dart, tool/jnigen.dart), which checks it is
// this app, newer and signed with this app's own certificates before
// Android's installer asks to confirm. Android itself refuses an update from
// another key, so the APK's signature is what Sparkle's Ed25519 is on macOS.
//
// The answers live in updates.json in the support directory: automatic
// checks, when it last looked, the newer release it found, the build the
// listener skipped, and the APK
// already downloaded (an update survives Android 11 stopping the app when
// "Install unknown apps" is granted).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'apk_installer.g.dart';
import 'log.dart';
import 'transfer.dart' show TransferStatusException;

/// listenjar/app's releases. A test build can point elsewhere with
/// `--dart-define=LISTENJAR_RELEASES=http://10.0.2.2:8000` (the emulator's
/// host), serving `releases/latest/download/manifest-android-<abi>.json` and
/// `releases/download/<tag>/<asset>` as GitHub does.
const _releases = String.fromEnvironment('LISTENJAR_RELEASES', defaultValue: 'https://github.com/listenjar/app');

/// The ABI this app was installed as, which its update's APK must carry: the
/// one Dart runs as, named as tool/release.dart names the APKs.
final _platform = 'android-${switch (Abi.current()) {
  Abi.androidArm => 'armeabi-v7a',
  Abi.androidX64 => 'x86_64',
  _ => 'arm64-v8a',
}}';
final _feed = '$_releases/releases/latest/download/manifest-$_platform.json';
const _download = '$_releases/releases/download';
const _daily = Duration(days: 1);

/// A release from its manifest.
typedef ApkRelease = ({String version, int build, String tag, String asset, int length, String sha256});

/// Where an update stands, for the settings row, and the newer release that's
/// out, for its card.
typedef ApkUpdateState = ({String version, bool available, bool automatic, String? status, ApkFound? found});

/// A newer release than this app. [status] is how installing it goes, or
/// went, null until the listener takes it; [busy] while it does, and [stops]
/// while [stopApkUpdate] still can.
typedef ApkFound = ({String version, int length, String? status, bool busy, bool stops});

/// ApkInstaller refused a downloaded APK (signature, package, version or Android floor).
final class ApkUpdateRefused implements Exception {
  const ApkUpdateRefused(this.message);
  final String message;
  @override
  String toString() => message;
}

/// ApkInstaller or Android's PackageInstaller failed to install an update.
final class ApkUpdateFailed implements Exception {
  const ApkUpdateFailed(this.message);
  final String message;
  @override
  String toString() => message;
}

/// This app and its update, once [startApkUpdates] has looked.
final apkUpdates = ValueNotifier<ApkUpdateState?>(null);

/// A newer release waiting for the listener's answer (UpdatePrompt).
final apkOffer = ValueNotifier<ApkRelease?>(null);

final _log = Logger('updates');

final Context _context = androidApplicationContext.as(Context.type);
int _build = 0;
Map<String, Object?> _prefs = {};
late final File _prefsFile;
late final Directory _cache;
CancellationToken? _working;
Timer? _timer;
ApkInstaller$Listener? _listener;

/// The release ApkInstaller is installing.
ApkRelease? _installing;

/// The newest release looked up, while it's newer than this app.
ApkRelease? _found;

/// How installing [_found] goes; null until the listener takes it.
({String status, bool busy, bool stops})? _progress;

void _set({Object? status = _same}) {
  final s = apkUpdates.value!;
  apkUpdates.value = (
    version: s.version,
    available: s.available,
    automatic: _prefs['automatic'] != false,
    status: identical(status, _same) ? s.status : status as String?,
    found: switch (_found) {
      null => null,
      // Skipped, it's out of sight, unless the listener took it after all, or
      // it was refused just now: its card says why.
      final r when _progress == null && _prefs['skipped'] == r.build => null,
      final r => (
        version: r.version,
        length: r.length,
        status: _progress?.status,
        busy: _progress?.busy ?? false,
        stops: _progress?.stops ?? false,
      ),
    },
  );
}

const _same = Object();

/// How installing the update goes, on its card and in the settings row, a tap
/// on which stops it.
void _say(String status, {bool busy = false, bool stops = false}) {
  _progress = (status: status, busy: busy, stops: stops);
  _set(status: stops ? '$status Tap to stop.' : status);
}

/// Keeps [release] as the one that's out, or none once this app is as new.
Future<void> _find(ApkRelease? release) async {
  final newer = release != null && release.build > _build ? release : null;
  if (newer?.build != _found?.build) _progress = null;
  _found = newer;
  if (newer == null) {
    _prefs.remove('found');
  } else {
    _prefs['found'] = _json(newer);
  }
  await _save();
}

/// Reads this app's version and the saved answers, with the newer release
/// found before this start, offers an update already downloaded, and checks
/// once a day while automatic checks are on.
Future<void> startApkUpdates() async {
  final available = ApkInstaller.updatesItself(_context);
  final version = ApkInstaller.version(_context)?.toDartString(releaseOriginal: true) ?? '';
  _build = ApkInstaller.build(_context);
  _prefsFile = File('${(await getApplicationSupportDirectory()).path}/updates.json');
  _cache = Directory('${(await getApplicationCacheDirectory()).path}/updates');
  try {
    _prefs = (jsonDecode(await _prefsFile.readAsString()) as Map).cast();
  } on Object {
    _prefs = {};
  }
  if (available) await _find(_release(_prefs['found']) ?? _release(_prefs['downloaded']));
  apkUpdates.value = (version: version, available: available, automatic: _prefs['automatic'] != false, status: null, found: null);
  _set();
  _log.info('${apkUpdates.value}');
  if (!available) return;
  final downloaded = _release(_prefs['downloaded']);
  // Not one that a newer release has come out since.
  if (downloaded != null && downloaded.build == _found?.build && await _verified(downloaded)) {
    apkOffer.value = downloaded;
  } else {
    await _forget();
  }
  _timer = Timer.periodic(const Duration(hours: 1), (_) => unawaited(_checkIfDue()));
  await _checkIfDue();
}

Future<void> _checkIfDue() async {
  if (_prefs['automatic'] == false || _working != null) return;
  final checked = DateTime.tryParse(_prefs['checkedAt'] as String? ?? '');
  if (checked != null && DateTime.now().difference(checked) < _daily) return;
  await checkApkUpdate(manual: false);
}

Future<void> setApkAutomatic(bool enabled) async {
  _prefs['automatic'] = enabled;
  await _save();
  _set();
  if (enabled) await _checkIfDue();
}

/// Looks for a newer release. Asked for, it offers even a skipped version and
/// says when there is none; while an update downloads, it stops it instead.
Future<void> checkApkUpdate({bool manual = true}) async {
  if (_working case final working?) {
    if (manual) working.cancel();
    return;
  }
  final token = _working = CancellationToken();
  if (manual) _set(status: 'Checking…');
  try {
    final release = await _latest(token);
    if (release.build <= _build) {
      _set(status: manual ? 'This is the newest version.' : null);
    } else {
      _set(status: null);
      if (manual || _prefs['skipped'] != release.build) apkOffer.value = release;
    }
  } on Object catch (e, stack) {
    // Installing took its place.
    if (!identical(_working, token)) return;
    _log.warning('Checking for updates failed', e, stack);
    _set(status: manual ? 'Couldn’t check: ${_why(e)}' : null);
  } finally {
    if (identical(_working, token)) _working = null;
  }
}

/// The newest release, kept as the one that's out if it's newer than this app.
Future<ApkRelease> _latest(CancellationToken token) async {
  final response = await http
    .get(Uri.parse(_feed))
    .asCancellable(token.merge(TimeoutCancellationToken(const Duration(seconds: 30))));
  if (response.statusCode != 200) throw TransferStatusException('GitHub', response.statusCode);
  final release = _release(jsonDecode(response.body));
  if (release == null) throw const FormatException('The release manifest is not for Android');
  _log.info('latest ${release.version} (${release.build}); this is $_build');
  _prefs['checkedAt'] = DateTime.now().toUtc().toIso8601String();
  await _find(release);
  return release;
}

/// The listener skipped [release]: automatic checks don't offer it again, and
/// its card goes.
Future<void> skipApkUpdate(ApkRelease release) async {
  _prefs['skipped'] = release.build;
  _progress = null;
  _set();
  await _save();
}

/// Installs the release that's out, from its card.
Future<void> installFoundApk() async {
  if (_found case final release?) await installApkUpdate(release);
}

/// Stops the update that's downloading.
void stopApkUpdate() => _working?.cancel();

/// Downloads [offered], or a newer release that came out since it was found,
/// unless it already is, checks it, and installs it: Android asks to confirm,
/// after "Install unknown apps" if Listenjar hasn't got it yet. Tapping the
/// settings row, or Stop on the card, while it downloads stops it.
Future<void> installApkUpdate(ApkRelease offered) async {
  if (_progress?.stops ?? false) return;
  // A check under way gives way: this looks for the newest release itself.
  _working?.cancel();
  final token = _working = CancellationToken();
  _say('Getting ready…', busy: true, stops: true);
  try {
    final release = await _newest(offered, token);
    final apk = await _downloaded(release, token);
    if (!ApkInstaller.canInstall(_context)) {
      _say('Allow Listenjar to install apps, then come back.', busy: true, stops: true);
      ApkInstaller.askToInstall(_context);
      await _resumed().asCancellable(token);
      if (!ApkInstaller.canInstall(_context)) {
        _say('Listenjar needs permission to install apps to update itself.');
        return;
      }
    }
    _say('Installing ${release.version}…', busy: true);
    _installing = release;
    _listener = ApkInstaller$Listener.implement($ApkInstaller$Listener(onStatus: _installed, onStatus$async: true));
    final path = apk.path.toJString();
    ApkInstaller.install(_context, path, _listener);
    path.release();
  } on CancelledException {
    _say('Update stopped.');
  } on Object catch (e, stack) {
    _log.warning('Installing update failed', e, stack);
    _say('Couldn’t update: ${_why(e)}');
  } finally {
    _working = null;
  }
}

/// The newest release, or [offered] when GitHub doesn't say: an APK already
/// downloaded installs offline, and a download says what's wrong itself.
Future<ApkRelease> _newest(ApkRelease offered, CancellationToken token) async {
  try {
    final latest = await _latest(token);
    return latest.build > offered.build ? latest : offered;
  } on Object catch (e, stack) {
    token.throwIfCancelled();
    _log.warning('Looking for a newer update failed', e, stack);
    return offered;
  }
}

/// ApkInstaller's word on the install. Success ends this process. An APK it
/// refuses (not Listenjar, not newer, not from Listenjar's key) is deleted,
/// and automatic checks stop offering that build.
void _installed(JString? status, JString? message) {
  final s = status?.toDartString(releaseOriginal: true);
  final why = message?.toDartString(releaseOriginal: true);
  switch (s) {
    case 'refused':
      final reason = why ?? 'the download isn’t a Listenjar update.';
      _log.warning('Android update refused', ApkUpdateRefused(reason));
      _say('Couldn’t update: $reason');
      final skipped = _installing;
      _installing = null;
      unawaited(_refuse(skipped));
    case 'confirming':
      _log.info('Android update confirming');
      _say('Android asks you to confirm the update.');
    case 'cancelled':
      _log.info('Android update cancelled');
      _installing = null;
      _say('Update cancelled.');
    case 'installed':
      _log.info('Android update installed');
      _installing = null;
      _progress = null;
      _set(status: null);
    default:
      final reason = why ?? 'Android refused it.';
      _log.warning('Android update failed', ApkUpdateFailed(s == null || s == 'failed' ? reason : '$s: $reason'));
      _installing = null;
      _say('Couldn’t update: $reason');
  }
}

Future<void> _refuse(ApkRelease? release) async {
  if (release != null) _prefs['skipped'] = release.build;
  _prefs.remove('downloaded');
  await _save();
  if (await _cache.exists()) await _cache.delete(recursive: true);
}

/// The APK of [release] in the cache, downloaded now if it isn't already,
/// with the manifest's length and SHA-256.
Future<File> _downloaded(ApkRelease release, CancellationToken token) async {
  final apk = File('${_cache.path}/${release.asset}');
  if (await _verified(release)) return apk;
  await _forget();
  await _cache.create(recursive: true);
  final client = http.Client();
  final sink = apk.openWrite();
  try {
    _say('Downloading ${release.version}…', busy: true, stops: true);
    final response = await client.send(http.Request('GET', Uri.parse('$_download/${release.tag}/${release.asset}'))).asCancellable(token);
    if (response.statusCode != 200) throw TransferStatusException('GitHub', response.statusCode);
    var received = 0;
    var shown = -1;
    await for (final chunk in response.stream) {
      token.throwIfCancelled();
      sink.add(chunk);
      received += chunk.length;
      final percent = received * 100 ~/ release.length;
      if (percent != shown) {
        shown = percent;
        _say('Downloading ${release.version}… $percent%.', busy: true, stops: true);
      }
    }
    await sink.close();
    if (!await _verified(release)) throw const FormatException('the download differs from the release');
    _prefs['downloaded'] = _json(release);
    await _save();
    return apk;
  } on Object {
    await sink.close().catchError((_) {});
    await _forget();
    rethrow;
  } finally {
    client.close();
  }
}

Future<bool> _verified(ApkRelease release) async {
  final apk = File('${_cache.path}/${release.asset}');
  if (!await apk.exists() || await apk.length() != release.length) return false;
  return (await sha256.bind(apk.openRead()).first).toString() == release.sha256;
}

/// Deletes downloaded APKs.
Future<void> _forget() async {
  if (_prefs.remove('downloaded') != null) await _save();
  if (await _cache.exists()) await _cache.delete(recursive: true);
}

/// Completes the next time the app comes back to the foreground.
Future<void> _resumed() {
  final back = Completer<void>();
  late final AppLifecycleListener listener;
  listener = AppLifecycleListener(onResume: () {
    listener.dispose();
    back.complete();
  });
  return back.future;
}

Future<void> _save() => _prefsFile.writeAsString(jsonEncode(_prefs));

ApkRelease? _release(Object? json) {
  if (json is! Map) return null;
  final (version, build, tag, asset, length, sha) =
    (json['version'], json['build'], json['tag'], json['asset'], json['length'], json['sha256']);
  if (version is! String || build is! int || tag is! String || asset is! String || length is! int || sha is! String) return null;
  if (json.containsKey('platform') && json['platform'] != _platform) return null;
  // Only a file name: it becomes a path in the cache.
  if (asset.contains('/') || asset.contains(r'\') || !asset.endsWith('.apk')) return null;
  return (version: version, build: build, tag: tag, asset: asset, length: length, sha256: sha);
}

Map<String, Object> _json(ApkRelease r) =>
  {'version': r.version, 'build': r.build, 'tag': r.tag, 'asset': r.asset, 'length': r.length, 'sha256': r.sha256};

String _why(Object e) => switch (e) {
  SocketException() || http.ClientException() => 'no connection to GitHub.',
  CancelledException() => 'it took too long.',
  TransferStatusException(:final statusCode) => 'GitHub answered $statusCode.',
  HttpException(:final message) || FormatException(:final message) => '$message.',
  JThrowable(:final message) => message,
  _ => '$e',
};

/// Privacy-safe update context for kaput reports (diagnostics.dart).
Map<String, Object?> apkUpdatesContext() => {
  'abi': switch (Abi.current()) {
    Abi.androidArm => 'armeabi',
    Abi.androidX64 => 'x86_64',
    _ => 'arm64',
  },
  if (apkUpdates.value?.version case final version? when version.isNotEmpty) 'currentVersion': version,
  if (_build > 0) 'currentBuild': _build,
  if (_installing case final release?) ...{
    'targetVersion': release.version,
    'targetBuild': release.build,
  },
};

/// For `ext.listenjar.state`.
Map<String, Object?> apkUpdatesState() => {
  'build': _build,
  'offer': apkOffer.value?.version,
  if (apkUpdates.value?.found case final found?) 'found': {
    'version': found.version,
    'status': found.status,
    'busy': found.busy,
    'stops': found.stops,
  },
  'prefs': _prefs,
  'timer': _timer?.isActive,
};
