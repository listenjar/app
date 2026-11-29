// YouTube for UI tests: youtube-web-mock, from the listenjar monorepo's
// mock-servers submodule, an HTTPS proxy that answers for YouTube's hosts
// itself and forwards nothing. Its media is youtube-web-mock:generate-fixtures'.
import 'dart:async';
import 'dart:io';

/// Where mock-servers is, from packages/desktop: the monorepo's, unless
/// LISTENJAR_MOCK_SERVERS names another checkout (the app's own repo has none).
final _module = Directory(
  '${Platform.environment['LISTENJAR_MOCK_SERVERS'] ?? '../../../../packages/mock-servers'}/youtube-web-mock',
).absolute;

typedef YouTube = ({int port, File ca, Process process});

/// Builds the mock and runs it on a free port of this machine, until it
/// answers; the certificate authority it signs as goes in [home]. Both happen
/// in its module, with the Go and the ffprobe mock-servers' mise.toml pins.
Future<YouTube> startYouTube(Directory home) async {
  final fixtures = Directory('${_module.path}/fixtures/youtube');
  if (!fixtures.existsSync()) {
    throw StateError(
      '${fixtures.path} is missing. In the listenjar monorepo: git submodule update --init packages/mock-servers '
      'and moon run youtube-web-mock:generate-fixtures. Elsewhere, set LISTENJAR_MOCK_SERVERS to such a checkout.',
    );
  }
  final binary = File('build/youtube-web-mock').absolute;
  final build = await Process.run(
    'go',
    ['build', '-o', binary.path, './cmd/youtube-web-mock'],
    workingDirectory: _module.path,
  );
  if (build.exitCode != 0) throw StateError('youtube-web-mock doesn’t build:\n${build.stderr}');

  final free = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = free.port;
  await free.close();
  final ca = File('${home.path}/youtube-ca.pem');
  final process = await Process.start(
    binary.path,
    const [],
    workingDirectory: _module.path,
    environment: {
      'YOUTUBE_WEB_MOCK_ADDRESS': '127.0.0.1:$port',
      'YOUTUBE_WEB_MOCK_CA_FILE': ca.path,
      'YOUTUBE_WEB_MOCK_FIXTURE_DIRECTORY': fixtures.path,
    },
  );
  unawaited(process.stdout.listen(stdout.add).asFuture<void>());
  unawaited(process.stderr.listen(stderr.add).asFuture<void>());
  int? exited;
  unawaited(process.exitCode.then((code) => exited = code));

  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  final waited = Stopwatch()..start();
  try {
    while (true) {
      if (exited != null) throw StateError('youtube-web-mock exited with $exited');
      if (waited.elapsed > const Duration(seconds: 30)) {
        process.kill(ProcessSignal.sigkill);
        throw StateError('youtube-web-mock isn’t up');
      }
      try {
        final response = await (await client.getUrl(Uri.http('127.0.0.1:$port', '/healthz'))).close();
        await response.drain<void>();
        if (response.statusCode == HttpStatus.noContent) return (port: port, ca: ca, process: process);
      } on SocketException catch (_) {
        // Not listening yet.
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  } finally {
    client.close(force: true);
  }
}

Future<void> stopYouTube(YouTube youtube) async {
  youtube.process.kill();
  await youtube.process.exitCode;
}
