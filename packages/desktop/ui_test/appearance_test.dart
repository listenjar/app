// Light and dark (settings_page.dart's Appearance): as the device is, until
// the listener chooses one, which stands whatever the device does and is kept.
// A sheet that's open changes with the page under it.
import 'dart:ui' show ImageByteFormat;

import 'package:desktop/library.dart' show Appearance, Library;
import 'package:desktop/main.dart' show control;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:flutter/rendering.dart' show OffsetLayer;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('the app is light or dark as the device is, or as chosen in Settings', (ui) async {
  final tester = ui.tester;
  addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

  /// Whether what's drawn at [at] is dark.
  Future<bool> dark(Offset at) async {
    await tester.pump();
    final view = tester.binding.renderViews.single;
    // One physical pixel of the window, as it's drawn.
    // ignore: invalid_use_of_protected_member
    final image = await (view.layer! as OffsetLayer).toImage(at * tester.view.devicePixelRatio & const Size(1, 1));
    final pixel = (await image.toByteData(format: ImageByteFormat.rawStraightRgba))!;
    image.dispose();
    return Color.fromARGB(255, pixel.getUint8(0), pixel.getUint8(1), pixel.getUint8(2)).computeLuminance() < 0.2;
  }

  void device(Brightness brightness) => tester.platformDispatcher.platformBrightnessTestValue = brightness;
  Offset corner() => tester.view.physicalSize.bottomRight(Offset.zero) / tester.view.devicePixelRatio - const Offset(12, 12);

  device(Brightness.light);
  await ui.settings(SettingsPane.appearance);
  expect(await dark(corner()), isFalse, reason: 'light, as the device is');
  device(Brightness.dark);
  expect(await dark(corner()), isTrue, reason: 'dark, as the device is now');

  await ui.click(find.text('Light'));
  expect(await dark(corner()), isFalse, reason: 'light, on a dark device');
  await ui.click(find.text('Dark'));
  device(Brightness.light);
  expect(await dark(corner()), isTrue, reason: 'dark, on a light device');
  expect((await Library.open()).appearance, Appearance.dark, reason: 'as the next launch finds it');

  await ui.click(find.text('System'));
  expect(await dark(corner()), isFalse, reason: 'as the device is again');

  // A phone's Up Next is a sheet over the page.
  await ui.window(const Size(390, 760));
  control(ui.services, const {'action': 'open', 'upNext': ''});
  final sheet = find.byType(BottomSheet);
  await ui.until('Up Next', () => sheet.evaluate().isNotEmpty && tester.getRect(sheet).bottom <= 760);
  Offset edge() => tester.getRect(sheet).bottomLeft + const Offset(12, -12);
  expect(await dark(edge()), isFalse);
  device(Brightness.dark);
  expect(await dark(edge()), isTrue, reason: 'the open sheet went dark with the page');
});
