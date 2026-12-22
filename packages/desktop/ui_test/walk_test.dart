// Option with the up and down arrows walks the sidebar, around its ends.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library_page.dart' show LibraryPage;
import 'package:desktop/shell.dart' show Section;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('option and the arrows walk the sidebar, around its ends', (ui) async {
  // More than the sidebar's height holds.
  const count = 40;
  for (var i = 0; i < count; i++) {
    await ui.services.podcasts.follow(ui.podcast.feedOf('Show $i'), CancellationToken());
  }
  final shows = [for (final p in ui.services.library.podcasts) p.title];
  expect(shows, hasLength(count));
  final sections = [for (final s in Section.values) if (s != Section.settings) s.label];
  final rows = [...sections, ...shows, Section.settings.label];

  Finder row(String label) =>
    find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_RailItem'));

  /// [label]'s row has the pill, and is in sight.
  void at(String label) {
    final found = row(label).hitTestable();
    expect(found, findsOneWidget, reason: '$label is in sight');
    final semantics = find.descendant(of: found, matching: find.byWidgetPredicate((w) => w is Semantics && w.properties.label == label));
    expect(ui.tester.widget<Semantics>(semantics).properties.selected, isTrue, reason: '$label is in front');
  }

  Future<void> down() => ui.press(LogicalKeyboardKey.arrowDown, alt: true);
  Future<void> up() => ui.press(LogicalKeyboardKey.arrowUp, alt: true);

  // Through Search, whose field takes focus, and out again.
  for (final label in [...rows.skip(1), ...rows.take(2)]) {
    await down();
    at(label);
  }
  for (final label in [rows.first, ...rows.reversed]) {
    await up();
    at(label);
  }

  // From a text field.
  await ui.sidebar(Section.search.label);
  await ui.click(find.byType(TextField).hitTestable());
  await down();
  at(Section.downloads.label);

  // From a row clicked.
  await ui.sidebar(shows[1]);
  await up();
  at(shows[0]);
  await up();
  at(Section.downloads.label);

  // Faster than frames.
  await ui.tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  for (var i = 0; i < 4; i++) {
    await ui.tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  }
  await ui.tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  await ui.until('the fourth show', () => row(shows[3]).evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.arrowUp, alt: true);
  at(shows[2]);

  // Through a section with a show on top, which has the pill.
  await ui.sidebar(Section.library.label);
  await ui.click(find.descendant(of: find.byType(LibraryPage), matching: find.text(shows[5])));
  at(shows[5]);
  await down();
  at(shows[6]);
  await ui.sidebar(Section.home.label);
  await down();
  at(shows[5]);
  await down();
  at(Section.search.label);
  await up();
  at(shows[5]);
  await up();
  at(Section.home.label);
});
