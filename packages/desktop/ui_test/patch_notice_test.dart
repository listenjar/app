// An update that waits for the next start says so on Listen Now, Library and
// Settings, and restarts the app from there: a patch, or a version Sparkle
// downloaded. None waiting, none of those pages says anything.
import 'package:desktop/patch_notice.dart' show restartApp;
import 'package:desktop/patches.dart' show patches;
import 'package:desktop/updates.dart' show updates;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('a waiting update offers to restart', (ui) async {
  var restarted = 0;
  final real = restartApp;
  restartApp = () async => restarted++;
  addTearDown(() {
    restartApp = real;
    patches.value = null;
    updates.value = null;
  });
  final restart = find.widgetWithText(TextButton, 'Restart to update').hitTestable();
  const state = (version: '1.2.3', available: true, canCheck: true, automatic: true, automaticDownloads: true, status: null, ready: null, restarts: true);

  await ui.sidebar('Library');
  await ui.tester.pump();
  expect(restart, findsNothing);

  // Running the patch it would run next: nothing to do.
  patches.value = (running: 4, next: 4);
  await ui.tester.pump();
  expect(restart, findsNothing);

  // A runner that can't restart the app says how to.
  patches.value = (running: 4, next: 5);
  await ui.until('the notice', () => find.text('An update is ready').evaluate().isNotEmpty);
  expect(find.text('Quit Listenjar and open it again to finish updating.'), findsOneWidget);
  expect(restart, findsNothing);

  updates.value = state;
  await ui.until('the notice on Library', () => restart.evaluate().isNotEmpty);
  await ui.click(restart);
  expect(restarted, 1);

  await ui.sidebar('Listen Now');
  await ui.until('the notice on Listen Now', () => restart.evaluate().isNotEmpty);
  await ui.click(restart);
  expect(restarted, 2);

  await ui.sidebar('Settings');
  await ui.until('the notice on Settings', () => restart.evaluate().isNotEmpty);
  await ui.click(restart);
  expect(restarted, 3);

  // A version Sparkle downloaded, which installs as the app quits: by name.
  patches.value = (running: 5, next: 5);
  await ui.tester.pump();
  expect(restart, findsNothing);
  updates.value = (version: state.version, available: true, canCheck: true, automatic: true, automaticDownloads: true, status: null, ready: '1.2.4', restarts: true);
  await ui.until('the version that waits', () => find.text('Listenjar 1.2.4 is ready').evaluate().isNotEmpty);
  await ui.click(restart);
  expect(restarted, 4);
});
