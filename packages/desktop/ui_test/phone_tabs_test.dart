// A phone's tabs: every label on one line, on a small phone with large text
// too, and Settings among them, a tap away from any page.
import 'package:desktop/settings_page.dart' show SettingsPage, SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show JSONMethodCodec, MethodCall;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('Settings is a tab on a phone', size: const Size(390, 760), (ui) async {
  final tester = ui.tester;
  Finder tab(Section section) => find.descendant(of: find.byType(NavigationBar), matching: find.text(section.label));
  final first = find.byType(SettingsPage).hitTestable();
  const tabs = [Section.home, Section.library, Section.search, Section.settings];
  expect(
    [for (final label in tester.widgetList<NavigationDestination>(find.byType(NavigationDestination))) label.label],
    [for (final section in tabs) section.label],
  );

  // As large as the bar's labels ever get.
  tester.platformDispatcher.textScaleFactorTestValue = 1.3;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  for (final width in [320.0, 390.0]) {
    await ui.window(Size(width, 640));
    for (final section in tabs) {
      await ui.click(tab(section));
      // Selected, a label is at its widest.
      final label = tester.renderObject<RenderParagraph>(tab(section));
      final lines = label.getBoxesForSelection(TextSelection(baseOffset: 0, extentOffset: section.label.length)).map((b) => b.top).toSet();
      expect(lines, hasLength(1), reason: '${section.label} at $width');
    }
  }
  tester.platformDispatcher.clearTextScaleFactorTestValue();

  await ui.click(tab(Section.library));
  expect(first, findsNothing);
  await ui.click(tab(Section.settings));
  expect(first, findsOneWidget);

  // On one of its pages, a second tap goes back to its first.
  await ui.click(find.descendant(of: first, matching: find.text(SettingsPane.playback.title)));
  expect(first, findsNothing);
  await ui.click(tab(Section.settings));
  expect(first, findsOneWidget);

  // Android's back leaves it for Listen Now, as from any tab.
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation', const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')), (_) {});
  await ui.until('Listen Now', () => first.evaluate().isEmpty);
});
