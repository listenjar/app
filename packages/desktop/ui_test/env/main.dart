// The one process UI tests run in (`moon run app:ui-test`): it serves a
// single Listenjar backend (mock_backend.dart), duckfunnel
// (mock_duckfunnel.dart), podcast host (podcast_host.dart) and YouTube
// (youtube.dart), then runs the command
// after `--` with the way to them in its environment (addresses.dart). Every
// test, however many run at once, talks to these and to nothing else, and is
// kept from the others by what it names its own (its account's email, its
// shows). The command runs in UTC and en_US, whatever this machine's, and
// keeps everything in a directory that goes with the run.
//
//   dart ui_test/env/main.dart -- flutter test ui_test
//
// Exits as the command does, or with 1 when a test asked the backend, the
// duckfunnel or the podcast host for something it doesn't have. One at a time in a checkout: flutter test rewrites
// build/native_assets, which another run may be loading, so a second run
// waits for the first.
import 'dart:async';
import 'dart:io';

import 'addresses.dart';
import 'mock_backend.dart';
import 'mock_duckfunnel.dart';
import 'podcast_host.dart';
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

  final unknown = <String>[];
  final home = await Directory.systemTemp.createTemp('listenjar-ui-test');
  final servers = {
    Address.backend: await serveBackend(unknown),
    Address.podcasts: await servePodcasts(unknown),
    Address.duckfunnel: await serveDuckfunnel(unknown),
  };
  var code = 1;
  YouTube? youtube;
  try {
    youtube = await startYouTube(home);
    final command = await Process.start(
      executable,
      arguments,
      mode: ProcessStartMode.inheritStdio,
      environment: {
        for (final MapEntry(key: address, value: server) in servers.entries) address.variable: '${server.port}',
        Address.youtube.variable: '${youtube.port}',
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
  } finally {
    if (youtube != null) await stopYouTube(youtube);
    for (final server in servers.values) {
      await server.close(force: true);
    }
    await home.delete(recursive: true);
  }
  if (unknown.isNotEmpty) {
    stderr.writeln('UI tests asked for what ui_test/env’s mocks don’t have; add it there:');
    for (final what in unknown.toSet()) {
      stderr.writeln('  $what');
    }
    if (code == 0) code = 1;
  }
  exit(code);
}
