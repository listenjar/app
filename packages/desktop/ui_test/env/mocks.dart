// The mocks UI tests run against: the listenjar monorepo's mock-servers
// submodule (packages/mock-servers), each built into build/ and run on a free
// port of this machine until it answers. The app in a browser runs its tests
// against the same ones (apps/app-web in the monorepo).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Where mock-servers is, from packages/desktop: the monorepo's, unless
/// LISTENJAR_MOCK_SERVERS names another checkout (the app's own repo has none).
final mockServers = Directory(Platform.environment['LISTENJAR_MOCK_SERVERS'] ?? '../../../../packages/mock-servers').absolute;

typedef Mock = ({String name, int port, Process process});

/// Builds mock-servers' [name] and runs it on a free port, given to it as
/// [address] (`127.0.0.1:<port>`), with [environment] besides, until its
/// /healthz answers 204. Both happen in its module, with the Go
/// mock-servers' mise.toml pins.
Future<Mock> startMock(String name, String address, {Map<String, String> environment = const {}}) async {
  final module = Directory('${mockServers.path}/$name');
  if (!module.existsSync()) {
    throw StateError(
      '${module.path} is missing. In the listenjar monorepo: git submodule update --init packages/mock-servers. '
      'Elsewhere, set LISTENJAR_MOCK_SERVERS to a checkout of it.',
    );
  }
  final binary = File('build/$name').absolute;
  final build = await Process.run('go', ['build', '-o', binary.path, './cmd/$name'], workingDirectory: module.path);
  if (build.exitCode != 0) throw StateError('$name doesn’t build:\n${build.stderr}');

  final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = free.port;
  await free.close();
  final process = await Process.start(
    binary.path,
    const [],
    workingDirectory: module.path,
    environment: {address: '127.0.0.1:$port', ...environment},
  );
  unawaited(process.stdout.listen(stdout.add).asFuture<void>());
  unawaited(process.stderr.listen(stderr.add).asFuture<void>());
  int? exited;
  unawaited(process.exitCode.then((code) => exited = code));

  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final waited = Stopwatch()..start();
  try {
    while (true) {
      if (exited != null) throw StateError('$name exited with $exited');
      if (waited.elapsed > const Duration(seconds: 30)) {
        process.kill(ProcessSignal.sigkill);
        throw StateError('$name isn’t up');
      }
      try {
        final response = await (await client.getUrl(Uri.http('127.0.0.1:$port', '/healthz'))).close();
        await response.drain<void>();
        if (response.statusCode == HttpStatus.noContent) return (name: name, port: port, process: process);
      } on SocketException catch (_) {
        // Not listening yet.
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  } finally {
    client.close(force: true);
  }
}

/// What [mock] was asked that it doesn't have, each prefixed with its name.
Future<List<String>> unknownTo(Mock mock) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final response = await (await client.getUrl(Uri.http('127.0.0.1:${mock.port}', '/test/unknown'))).close();
    final unknown = jsonDecode(await utf8.decodeStream(response)) as List<Object?>;
    return [for (final what in unknown) '${mock.name}: $what'];
  } finally {
    client.close(force: true);
  }
}

Future<void> stopMock(Mock mock) async {
  mock.process.kill();
  await mock.process.exitCode;
}
