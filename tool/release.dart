// The Linux and Android packages of a release, as packages/desktop/pubspec.yaml
// versions it (tool/release-tag.sh):
//
//   dart tool/release.dart build PLATFORM  build and package linux or android
//
// .github/workflows/release.yaml builds every platform of a tag into
// build/release/: macOS and Windows with
// tool/package-macos.sh and tool/package-windows.ps1, Linux and Android with
// `build` here (Listenjar-<version>-linux-x64.tar.gz, -android-<abi>.apk), and
// tool/release.ts signs the updates, writes the appcasts and publishes.
//
// Android: `build android` refuses an APK not signed with the release key
// whose certificate passkeys.ts lists (android/app/build.gradle.kts signs
// with it): Android updates an app only with the key it was installed with.
import 'dart:io';
import 'dart:math';

const _manifest = 'packages/desktop/pubspec.yaml';
const _platforms = ['linux', 'android'];

/// Android's release APKs, one per ABI (`flutter build apk --split-per-abi`),
/// as tool/release.ts and lib/apk_updates.dart name them.
const _abis = ['arm64-v8a', 'armeabi-v7a', 'x86_64'];

final _root = File.fromUri(Platform.script).absolute.parent.parent;
final _app = Directory('${_root.path}/packages/desktop');
final _out = Directory('${_root.path}/build/release');

Future<void> main(List<String> args) async {
  switch (args) {
    case ['build', final platform] when _platforms.contains(platform):
      await _build(platform);
    default:
      stderr.writeln('usage: dart tool/release.dart build ${_platforms.join('|')}');
      exit(64);
  }
}

/// X.Y.Z, of the checked-out pubspec.
String _version() {
  final manifest = File('${_root.path}/$_manifest').readAsStringSync();
  final lines = RegExp(r'^version: (\S+)[ \t]*$', multiLine: true).allMatches(manifest).toList();
  final match = lines.length == 1
      ? RegExp(r'^((?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){2})\+[1-9]\d*$').firstMatch(lines.single.group(1)!)
      : null;
  if (match == null) throw StateError('$_manifest needs one `version: X.Y.Z+BUILD`');
  return match.group(1)!;
}

// build ----------------------------------------------------------------------

Future<void> _build(String platform) async {
  final version = _version();
  final name = 'Listenjar-$version-$platform';
  final target = switch (platform) {
    // One APK per ABI, each with the build number as its versionCode
    // (android/gradle.properties).
    'android' => ['apk', '--split-per-abi'],
    _ => [platform],
  };
  // Who a release counts its use as (lib/config.dart), none if not given.
  final analytics = Platform.environment['LISTENJAR_ANALYTICS'] ?? '';
  await _stream('flutter', ['build', ...target, '--release', '--dart-define=LISTENJAR_ANALYTICS=$analytics'], workingDirectory: _app.path);
  _out.createSync(recursive: true);

  switch (platform) {
    case 'linux':
      final bundle = '${_app.path}/build/linux/x64/release/bundle';
      final staged = Directory('${_out.path}/.$name')..createSync();
      try {
        await _stream('cp', ['-R', bundle, '${staged.path}/Listenjar']);
        await _stream('tar', ['-C', staged.path, '-czf', '${_out.path}/$name-x64.tar.gz', 'Listenjar']);
      } finally {
        staged.deleteSync(recursive: true);
      }
    case 'android':
      for (final abi in _abis) {
        final apk = '${_app.path}/build/app/outputs/flutter-apk/app-$abi-release.apk';
        _checkSigner(apk);
        File(apk).copySync('${_out.path}/$name-$abi.apk');
      }
  }
  for (final file in _out.listSync().whereType<File>()) {
    stdout.writeln('Packaged ${file.path} (${file.lengthSync()} bytes)');
  }
}

// Android signing ------------------------------------------------------------

/// The release certificate's SHA-256 as lowercase hex, from passkeys.ts,
/// which also lets the app's passkeys through.
String _releaseCertificate() {
  final passkeys = File('${_root.path}/passkeys.ts').readAsStringSync();
  final fingerprints = RegExp(r'"((?:[0-9A-F]{2}:){31}[0-9A-F]{2})"').allMatches(passkeys).toList();
  if (fingerprints.length != 1) throw StateError('passkeys.ts needs exactly one Android certificate SHA-256');
  return fingerprints.single.group(1)!.replaceAll(':', '').toLowerCase();
}

/// Fails unless [apk] verifies and its only signer is the release certificate.
void _checkSigner(String apk) {
  final certificate = _releaseCertificate();
  final sdk = Platform.environment['ANDROID_HOME'] ?? Platform.environment['ANDROID_SDK_ROOT'];
  final tools = sdk == null ? null : Directory('$sdk/build-tools');
  final versions = tools != null && tools.existsSync() ? tools.listSync().whereType<Directory>().toList() : <Directory>[];
  if (versions.isEmpty) throw StateError('No Android build-tools (apksigner) under ANDROID_HOME');
  String name(Directory d) => d.path.split(Platform.pathSeparator).last;
  versions.sort((a, b) => _compareVersions(name(a), name(b)));
  final apksigner = '${versions.last.path}/apksigner';
  final output = _run(apksigner, ['verify', '--print-certs', apk]);
  final signers = RegExp(r'certificate SHA-256 digest: ([0-9a-f]{64})').allMatches(output).map((m) => m.group(1)).toSet();
  if (signers.length != 1 || signers.single != certificate) {
    throw StateError('$apk is signed by ${signers.join(', ')}, not the release certificate $certificate');
  }
  stdout.writeln('Signed with the release certificate $certificate');
}

int _compareVersions(String a, String b) {
  final x = a.split(RegExp(r'[.-]')).map((p) => int.tryParse(p) ?? -1).toList();
  final y = b.split(RegExp(r'[.-]')).map((p) => int.tryParse(p) ?? -1).toList();
  for (var i = 0; i < max(x.length, y.length); i++) {
    final c = (i < x.length ? x[i] : 0).compareTo(i < y.length ? y[i] : 0);
    if (c != 0) return c;
  }
  return 0;
}

// processes ------------------------------------------------------------------

String _run(String command, List<String> args) {
  final result = Process.runSync(command, args, workingDirectory: _root.path, runInShell: Platform.isWindows);
  if (result.exitCode != 0) {
    throw ProcessException(command, args, '${result.stderr}'.trim(), result.exitCode);
  }
  return result.stdout as String;
}

Future<void> _stream(String command, List<String> args, {String? workingDirectory}) async {
  final process = await Process.start(command, args,
      workingDirectory: workingDirectory ?? _root.path,
      mode: ProcessStartMode.inheritStdio,
      runInShell: Platform.isWindows);
  final code = await process.exitCode;
  if (code != 0) throw ProcessException(command, args, 'exit $code', code);
}
