// Stay in the Dock (settings_page.dart's Appearance, on a Mac): on until the
// listener turns it off, which is kept. What the Dock then shows is the
// system's (tray.dart), which these tests have none of: look at it in app:dev.
import 'package:desktop/library.dart' show Library;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('a Mac keeps the Dock icon with the window closed, unless turned off in Settings', (ui) async {
  final row = find.text('Stay in the Dock');
  bool on() => ui.tester
    .widget<Switch>(find.descendant(of: find.ancestor(of: row, matching: find.byType(InkWell)).first, matching: find.byType(Switch)))
    .value;
  Future<bool> atNextLaunch() async => (await Library.open()).staysInDock;

  await ui.settings(SettingsPane.appearance);
  expect((on(), await atNextLaunch()), (true, true), reason: 'on, with nothing chosen');

  await ui.click(row);
  expect((on(), await atNextLaunch()), (false, false), reason: 'off, and kept');

  await ui.click(row);
  expect((on(), await atNextLaunch()), (true, true), reason: 'on again, and kept');
});
