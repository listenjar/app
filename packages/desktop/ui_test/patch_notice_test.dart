// An update that waits for the next start says so on Listen Now, Library and
// Settings, and restarts the app from there: a patch, or a version Sparkle
// downloaded. A version that's out for Android stays on those pages too, and
// installs from there. None waiting, none of them says anything.
import 'package:desktop/patch_notice.dart' show installFound, restartApp;
import 'package:desktop/patches.dart' show patches;
import 'package:desktop/updates.dart' show updates;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('a waiting update offers to restart', (ui) async {
  var restarted = 0;
  final real = restartApp;
  restartApp = () async => restarted++;
  var installed = 0;
  final realInstall = installFound;
  installFound = () async => installed++;
  addTearDown(() {
    restartApp = real;
    installFound = realInstall;
    patches.value = null;
    updates.value = null;
  });
  final restart = find.widgetWithText(TextButton, 'Restart to update').hitTestable();
  const state = (version: '1.2.3', available: true, canCheck: true, automatic: true, automaticDownloads: true, status: null, ready: null, restarts: true, found: null);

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
  updates.value = (version: state.version, available: true, canCheck: true, automatic: true, automaticDownloads: true, status: null, ready: '1.2.4', restarts: true, found: null);
  await ui.until('the version that waits', () => find.text('Listenjar 1.2.4 is ready').evaluate().isNotEmpty);
  await ui.click(restart);
  expect(restarted, 4);

  // A version that's out for Android, on a phone, over a patch that waits:
  // installing it takes the app past the patch.
  void out({String? status, bool busy = false, bool stops = false}) => updates.value = (
    version: '1.2.3', available: true, canCheck: true, automatic: true, automaticDownloads: null, status: status, ready: null, restarts: true,
    found: (version: '1.2.5', length: 58000000, status: status, busy: busy, stops: stops),
  );
  patches.value = (running: 5, next: 6);
  out();
  final update = find.widgetWithText(TextButton, 'Update').hitTestable();
  final stop = find.widgetWithText(TextButton, 'Stop').hitTestable();
  for (final page in ['Settings', 'Library', 'Listen Now']) {
    await ui.sidebar(page);
    await ui.until('the version on $page', () => find.text('Listenjar 1.2.5 is out').hitTestable().evaluate().isNotEmpty);
    expect(find.text('You have 1.2.3. The download is 58 MB.').hitTestable(), findsOneWidget);
    expect(restart, findsNothing);
  }
  await ui.window(const Size(360, 740));
  expect(ui.tester.getSize(update).height, greaterThanOrEqualTo(44));
  await ui.click(update);
  expect(installed, 1);

  // Downloading, it can be stopped; handed to Android, no more.
  out(status: 'Downloading 1.2.5… 40%.', busy: true, stops: true);
  await ui.until('the download', () => find.text('Downloading 1.2.5… 40%.').evaluate().isNotEmpty);
  expect(stop, findsOneWidget);
  expect(update, findsNothing);
  out(status: 'Installing 1.2.5…', busy: true);
  await ui.until('the install', () => find.text('Installing 1.2.5…').evaluate().isNotEmpty);
  expect(stop, findsNothing);
  expect(update, findsNothing);

  // Put off in Android's own dialog, it's still there to take.
  out(status: 'Update cancelled.');
  await ui.until('Update again', () => update.evaluate().isNotEmpty);
});
