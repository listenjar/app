// The sidebar's edge drags it wider and narrower, within limits that leave
// the page its room, and it's kept.
import 'package:desktop/main.dart' show App;
import 'package:desktop/shared_links.dart' show IncomingLinks;
import 'package:desktop/shell.dart' show Section;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('the sidebar resizes by its edge, and keeps its width', (ui) async {
  final tester = ui.tester;
  final edge = find.bySemanticsLabel('Sidebar width');

  /// What the listener sees of it: a row, in the panel's 8px padding.
  double width() {
    final row = find.ancestor(of: find.text(Section.downloads.label), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_RailItem'));
    return tester.getSize(row).width + 16;
  }

  Future<void> drag(double dx) async {
    final mouse = await tester.startGesture(tester.getCenter(edge), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 10; i++) {
      await mouse.moveBy(Offset(dx / 10, 0));
      await tester.pump();
    }
    await mouse.up();
    await tester.pump();
  }

  Future<void> window(double width) async {
    tester.view.physicalSize = Size(width, 800);
    await tester.pump();
    await tester.pump();
  }

  expect(width(), 216);
  // Under the sidebar, so before it.
  final title = find.text(Section.home.label).first;
  final page = tester.getTopLeft(title).dx;
  await drag(84);
  expect(width(), 300);
  expect(tester.getTopLeft(title).dx, greaterThan(page + 60), reason: 'the page moves over');

  await drag(500);
  expect(width(), 400, reason: 'no wider');
  await drag(-500);
  expect(width(), 180, reason: 'no narrower');
  await drag(120);

  await window(800);
  expect(width(), 256, reason: 'a narrow window keeps the page its room');
  await window(1200);
  expect(width(), 300, reason: 'and the width is back with the room');

  await tester.pumpWidget(const SizedBox());
  ui.services.library.reload();
  await tester.pumpWidget(App(services: ui.services, links: IncomingLinks(const [])));
  await ui.until('the window', () => edge.evaluate().isNotEmpty);
  expect(width(), 300, reason: 'kept');

  await tester.tap(edge, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tap(edge, kind: PointerDeviceKind.mouse);
  await tester.pump();
  expect(width(), 216, reason: 'double-clicked');
  await ui.sidebar(Section.queue.label);
  ui.services.library.reload();
  expect(ui.services.library.sidebarWidth, isNull);
});
