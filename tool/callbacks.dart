// Refuses the ways native code calls Dart that end the process once the Dart
// they call is gone (DEVELOPMENT.md's Native code): `moon run app:callbacks`,
// and every release.
//
// The app may use only those that go through a Dart port, which does nothing
// then: FFIgen's `listener` blocks and protocols, and JNIgen's `$async`
// methods. A package it ships may have others only if it's in [_reviewed].
import 'dart:convert';
import 'dart:io';

/// The packages that give native code functions of Dart's, and what takes them
/// back before Flutter's engine ends their isolate. Read a package's native
/// half before adding it, and again as it's upgraded.
const _reviewed = {
  'flutter': 'Only its experimental windows on desktop (_window_*.dart), which the app has none of.',
  'jni': 'Async methods post to a port, and blocking ones run only in an isolate still there.',
  'media_kit': "libmpv's wakeup callback, which lib/player_end.dart takes back by native finalizer.",
  'nativeapi': 'Every callback has a token, which a native finalizer revokes (lib/src/callbacks.dart).',
  'objective_c': 'Listener blocks and protocols post to a port.',
  'sky_engine': "dart:ffi's own.",
  'sqlite3': 'SQLite calls back only in a call from Dart, and a native finalizer closes what is left open.',
};

const _app = {'desktop', 'youtubei'};

/// Functions of Dart's that native code may call.
final _callback = RegExp(r'\bNativeCallable\b|\bPointer\s*\.\s*fromFunction\b|\bDartFn[A-Z_]');

/// FFIgen's blocks that call it as [_callback] does.
final _block = RegExp(r'\bObjCBlock_\w+\s*\.\s*(fromFunction|blocking)\b');

/// JNIgen's listeners, and FFIgen's protocols other than `implementAsListener`.
final _listener = RegExp(r'\.implement(AsBlocking|In)?\s*\(');

void main() {
  final root = Directory.fromUri(Platform.script.resolve('../'));
  final problems = [..._inApp(root), ..._inPackages(root)];
  if (problems.isEmpty) return;
  stderr.writeln(problems.join('\n'));
  exitCode = 1;
}

Iterable<String> _inApp(Directory root) sync* {
  for (final package in _app) {
    for (final file in _dart(Directory.fromUri(root.uri.resolve('packages/$package/lib/')))) {
      // Generated: what it offers is only a problem where it's used.
      if (file.path.endsWith('.g.dart')) continue;
      final code = _code(file);
      String at(Match match, String why) =>
          '${file.path.substring(root.path.length)}:${'\n'.allMatches(code.substring(0, match.start)).length + 1}: ${match[0]}: $why';
      for (final match in _callback.allMatches(code)) {
        yield at(match, 'ends the process when called after this isolate. Use FFIgen’s `listener`, JNIgen’s `\$async` or, '
            'for a C library, a port of Dart’s (Dart_PostCObject).');
      }
      for (final match in _block.allMatches(code)) {
        yield at(match, 'ends the process when called after this isolate, or makes its caller wait. Use `listener`.');
      }
      for (final match in _listener.allMatches(code)) {
        if (!_async(code, match.end)) yield at(match, 'makes its caller wait for this isolate. Give every method its `\$async: true`.');
      }
    }
  }
}

/// Whether a JNIgen `implement(` whose arguments start at [start] makes every
/// method async.
bool _async(String code, int start) {
  var depth = 1;
  var end = start;
  for (; end < code.length && depth > 0; end++) {
    if (code[end] == '(') depth++;
    if (code[end] == ')') depth--;
  }
  // The implementation's own arguments: `$X$Listener(arrived: …, arrived$async: true)`.
  final made = RegExp(r'\$\w+\$?\w*\(').firstMatch(code.substring(start, end));
  if (made == null) return false;
  final names = <String>{};
  depth = 1;
  for (final match in RegExp(r'[([{]|[)\]}]|([\w$]+):\s*(true\b)?').allMatches(code, start + made.end)) {
    if (match.start >= end || depth == 0) break;
    switch (match[0]!) {
      case '(' || '[' || '{':
        depth++;
      case ')' || ']' || '}':
        depth--;
      default:
        if (depth != 1) continue;
        if (!match[1]!.endsWith(r'$async') || match[2] != null) names.add(match[1]!);
    }
  }
  final methods = names.where((name) => !name.endsWith(r'$async'));
  return methods.isNotEmpty && methods.every((name) => names.contains('$name\$async'));
}

/// The packages [_app] ships, those only tests and generators use left out.
Iterable<String> _inPackages(Directory root) sync* {
  Map<String, dynamic> read(String name) =>
      jsonDecode(File.fromUri(root.uri.resolve('.dart_tool/$name')).readAsStringSync()) as Map<String, dynamic>;
  final dependencies = {
    for (final package in (read('package_graph.json')['packages'] as List).cast<Map<String, dynamic>>())
      package['name'] as String: (package['dependencies'] as List).cast<String>(),
  };
  final config = File.fromUri(root.uri.resolve('.dart_tool/package_config.json')).uri;
  final roots = {
    for (final package in (read('package_config.json')['packages'] as List).cast<Map<String, dynamic>>())
      package['name'] as String: config.resolve('${package['rootUri']}/'),
  };
  final shipped = <String>{};
  void ship(String package) {
    if (shipped.add(package)) dependencies[package]?.forEach(ship);
  }

  _app.forEach(ship);
  for (final package in shipped.difference({..._app, ..._reviewed.keys}).toList()..sort()) {
    final lib = Directory.fromUri(roots[package]!.resolve('lib/'));
    for (final file in _dart(lib)) {
      if (!_callback.hasMatch(_code(file))) continue;
      yield 'package:$package/${file.path.substring(lib.path.length)} gives native code a function of Dart’s. '
          'See that it’s taken back before its isolate ends, then add $package to _reviewed in tool/callbacks.dart.';
      break;
    }
  }
}

Iterable<File> _dart(Directory lib) => lib.existsSync()
    ? lib.listSync(recursive: true).whereType<File>().where((file) => file.path.endsWith('.dart'))
    : const [];

/// [file] with its comments' text left out, and their lines kept.
String _code(File file) => file.readAsStringSync().replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '');
