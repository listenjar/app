// The Linux and Android packages of a release, as packages/desktop/pubspec.yaml
// versions it (tool/release-tag.sh):
//
//   dart tool/release.dart build PLATFORM  build and package linux or android
//
// .github/workflows/release.yaml builds every platform of a tag into
// build/release/: macOS and Windows with
// tool/package-macos.sh and tool/package-windows.ps1, Linux and Android with
// `build` here (Listenjar-<version>-linux-<arch>.tar.gz, for this
// machine's architecture, and -android-<abi>.apk), and
// tool/release.ts signs the updates, writes the appcasts and publishes.
//
// Android: `build android` refuses an APK not signed with the release key
// whose certificate passkeys.ts lists (android/app/build.gradle.kts signs
// with it, and _split again): Android updates an app only with the key it was
// installed with.
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';

const _manifest = 'packages/desktop/pubspec.yaml';
const _platforms = ['linux', 'android'];

/// Android's release APKs, one per ABI, as tool/release.ts and
/// lib/apk_updates.dart name them.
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
  await _stream('node', ['tool/build.ts', 'release', platform]);
  _out.createSync(recursive: true);

  switch (platform) {
    case 'linux':
      // Flutter builds Linux for the machine it runs on.
      final arch = switch (Abi.current()) {
        Abi.linuxX64 => 'x64',
        Abi.linuxArm64 => 'arm64',
        final abi => throw UnsupportedError('Linux packages are built on x64 and arm64 Linux, not $abi'),
      };
      final bundle = '${_app.path}/build/linux/$arch/release/bundle';
      final staged = Directory('${_out.path}/.$name')..createSync();
      try {
        await _stream('cp', ['-R', bundle, '${staged.path}/Listenjar']);
        await _stream('tar', ['-C', staged.path, '-czf', '${_out.path}/$name-$arch.tar.gz', 'Listenjar']);
      } finally {
        staged.deleteSync(recursive: true);
      }
    case 'android':
      final universal = '${_app.path}/build/app/outputs/flutter-apk/app-release.apk';
      _checkSigner(universal);
      for (final abi in _abis) {
        final apk = '${_out.path}/$name-$abi.apk';
        _split(universal, abi, apk);
        _checkSigner(apk);
      }
  }
  for (final file in _out.listSync().whereType<File>()) {
    stdout.writeln('Packaged ${file.path} (${file.lengthSync()} bytes)');
  }
}

// Android APKs ---------------------------------------------------------------

/// Writes [apk], the [universal] one with only [abi]'s native libraries, signed
/// with the same key: under half the download. Shorebird builds no APK per ABI.
void _split(String universal, String abi, String apk) {
  final work = Directory.systemTemp.createTempSync('listenjar-apk');
  try {
    final one = File(universal).copySync('${work.path}/one.apk').path;
    final others = [
      for (final entry in const LineSplitter().convert(_run(_buildTool('aapt'), ['list', one])))
        if (entry.startsWith('lib/') && !entry.startsWith('lib/$abi/')) entry,
    ];
    if (others.isEmpty) throw StateError('$universal has no libraries but $abi\'s');
    _run(_buildTool('aapt'), ['remove', one, ...others]);
    final aligned = '${work.path}/aligned.apk';
    _run(_buildTool('zipalign'), ['-P', '16', '4', one, aligned]);
    _run(_buildTool('apksigner'), [
      'sign', '--v4-signing-enabled', 'false', ..._releaseKey(), '--out', apk, aligned,
    ]);
  } finally {
    work.deleteSync(recursive: true);
  }
}

/// The release key, from where android/app/build.gradle.kts takes it. Its
/// password stays out of the arguments, which any process can read.
List<String> _releaseKey() {
  final env = Platform.environment;
  String? given(String name) => (env[name] ?? '').isEmpty ? null : env[name];
  final secrets = '${env['HOME'] ?? env['USERPROFILE']}/.secrets/listenjar/desktop-signing/android';
  return [
    '--ks', given('ANDROID_KEYSTORE_PATH') ?? '$secrets/release.p12',
    '--ks-type', 'pkcs12',
    '--ks-key-alias', given('ANDROID_KEY_ALIAS') ?? 'listenjar',
    '--ks-pass', given('ANDROID_KEYSTORE_PASSWORD') == null ? 'file:$secrets/keystore-password' : 'env:ANDROID_KEYSTORE_PASSWORD',
  ];
}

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
  final output = _run(_buildTool('apksigner'), ['verify', '--print-certs', apk]);
  final signers = RegExp(r'certificate SHA-256 digest: ([0-9a-f]{64})').allMatches(output).map((m) => m.group(1)).toSet();
  if (signers.length != 1 || signers.single != certificate) {
    throw StateError('$apk is signed by ${signers.join(', ')}, not the release certificate $certificate');
  }
  stdout.writeln('Signed with the release certificate $certificate');
}

/// [tool] of the newest Android build-tools.
String _buildTool(String tool) {
  final sdk = Platform.environment['ANDROID_HOME'] ?? Platform.environment['ANDROID_SDK_ROOT'];
  final tools = sdk == null ? null : Directory('$sdk/build-tools');
  final versions = tools != null && tools.existsSync() ? tools.listSync().whereType<Directory>().toList() : <Directory>[];
  if (versions.isEmpty) throw StateError('No Android build-tools ($tool) under ANDROID_HOME');
  String name(Directory d) => d.path.split(Platform.pathSeparator).last;
  versions.sort((a, b) => _compareVersions(name(a), name(b)));
  return '${versions.last.path}/$tool';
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
