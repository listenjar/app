// The one process UI tests run in (`moon run app:ui-test`): it runs a single
// Listenjar backend, duckfunnel, podcast host and YouTube, the monorepo's
// mocks (mocks.dart), then runs the command after `--` with the way to
// them in its environment (addresses.dart). Every test, however many run at
// once, talks to these and to nothing else, and is kept from the others by
// what it names its own (its account's email, its shows). The command runs in
// UTC and en_US, whatever this machine's, and keeps everything in a directory
// that goes with the run.
//
//   dart ui_test/env/main.dart -- flutter test ui_test
//
// Exits as the command does, or with 1 when a test asked the backend, the
// duckfunnel or the podcast host for something it doesn't have. One at a
// time in a checkout: flutter test rewrites build/native_assets, which another
// run may be loading, so a second run waits for the first.
import 'dart:async';
import 'dart:io';

import 'addresses.dart';
import 'mocks.dart';
import 'youtube.dart';

Future<void> main(List<String> args) async {
  if (args.length < 2 || args.first != '--') {
    stderr.writeln('usage: dart ui_test/env/main.dart -- <command> [argument …]');
    exit(64);
  }
  final [_, executable, ...arguments] = args;

  // Held until this process exits, however it exits: the OS drops it.
  final lock = await File('build/ui-test.lock').create(recursive: true).then((f) => f.open(mode: FileMode.append));
  await lock.lock(FileLock.blockingExclusive);

  final home = await Directory.systemTemp.createTemp('listenjar-ui-test');
  final podcastsFuture = startMock(mockServer('podcast-host-mock'), 'PODCAST_HOST_MOCK_ADDRESS');
  final started = <Future<Object>>[
    podcastsFuture.then(
      (podcasts) => startMock(
        listenjarApiMock,
        'LISTENJAR_API_MOCK_ADDRESS',
        environment: {'DIRECTORY_UPSTREAM_URL': 'http://127.0.0.1:${podcasts.port}'},
      ),
    ),
    podcastsFuture,
    startMock(mockServer('duckfunnel-mock'), 'DUCKFUNNEL_MOCK_ADDRESS'),
    startYouTube(home),
  ];
  // Whichever started, stopped after, even when another didn't.
  final running = [
    for (final each in started) each.then<Object?>((mock) => mock, onError: (Object _) => null),
  ];
  var code = 1;
  final unknown = <String>[];
  try {
    final [backend as Mock, podcasts as Mock, duckfunnel as Mock, youtube as YouTube] = await Future.wait(started);
    final command = await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.inheritStdio,
      environment: {
        Address.backend.variable: '${backend.port}',
        Address.podcasts.variable: '${podcasts.port}',
        Address.duckfunnel.variable: '${duckfunnel.port}',
        Address.youtube.variable: '${youtube.mock.port}',
        youtubeCaVariable: youtube.ca.path,
        homeVariable: home.path,
        'TZ': 'UTC',
        'LANG': 'en_US.UTF-8',
        'LC_ALL': 'en_US.UTF-8',
      },
    );
    // Stopped, this stops the command and waits for it, so nothing is left
    // running without its servers.
    final signals = [
      for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm, ProcessSignal.sighup])
        signal.watch().listen((s) => command.kill(s == ProcessSignal.sighup ? ProcessSignal.sigterm : s)),
    ];
    code = await command.exitCode;
    for (final signal in signals) {
      unawaited(signal.cancel());
    }
    for (final mock in [backend, podcasts, duckfunnel]) {
      unknown.addAll(await unknownTo(mock));
    }
  } finally {
    for (final each in await Future.wait(running)) {
      switch (each) {
        case final Mock mock:
          await stopMock(mock);
        case (mock: final Mock mock, ca: _):
          await stopMock(mock);
      }
    }
    await home.delete(recursive: true);
  }
  if (unknown.isNotEmpty) {
    stderr.writeln('UI tests asked the mocks for what they don’t have; add it to the one named:');
    for (final what in unknown.toSet()) {
      stderr.writeln('  $what');
    }
    if (code == 0) code = 1;
  }
  exit(code);
}
