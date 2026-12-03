// Patches: the Dart of a release, changed where it's installed (DEVELOPMENT.md's
// Patches). Shorebird's updater, in the engine of GitHub Actions' releases,
// looks for one as the app starts, and the app runs it from its next start.
// That is the only time it looks, and the app stays open for weeks in the tray,
// so this looks every hour too. A patch taken back is dropped the same way.
import 'dart:async';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';

import 'log.dart';

/// The patch this process runs, and the one it would run started again; null
/// for the release as it was built.
typedef Patches = ({int? running, int? next});

/// Null until read, and in a build that takes none: a debug one, and any that
/// Shorebird didn't make (tool/build.ts).
final patches = ValueNotifier<Patches?>(null);

const _every = Duration(hours: 1);
final _log = Logger('patches');

Future<void> startPatches() async {
  // A browser has no patches: the page is whatever the server has.
  if (!kReleaseMode || kIsWeb) return;
  await _read(look: false);
  if (patches.value != null) Timer.periodic(_every, (_) => unawaited(_read(look: true)));
}

/// After the version, to listeners: ` (patch 3)`.
String get patchLabel => switch (patches.value?.running) {
  null => '',
  final number => ' (patch $number)',
};

/// For `ext.listenjar.state` (main.dart).
Map<String, Object?>? patchesState() => switch (patches.value) {
  null => null,
  final p => {'running': p.running, 'next': p.next},
};

Future<void> _read({required bool look}) async {
  try {
    final now = await Isolate.run(() => _ask(look: look));
    if (now != patches.value) _log.info('Runs ${now?.running ?? 'the release'}, next ${now?.next ?? 'the release'}');
    patches.value = now;
  } catch (e) {
    _log.warning('Not read', e);
  }
}

/// On an isolate of its own: the updater's calls wait for one another, on the
/// network too.
Future<Patches?> _ask({required bool look}) async {
  final updater = ShorebirdUpdater();
  if (!updater.isAvailable) return null;
  if (look && await updater.checkForUpdate() == UpdateStatus.outdated) await updater.update();
  return (running: (await updater.readCurrentPatch())?.number, next: (await updater.readNextPatch())?.number);
}
