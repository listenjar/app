// A show's menu marks its every episode played, and its every episode
// unplayed, which leaves the place in one the listener is partway through.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest('a show’s menu marks every episode played, or unplayed', (ui) async {
  const title = 'Marked all at once';
  const place = Duration(minutes: 2);
  final (library, player) = (ui.services.library, ui.services.player);
  final show = await ui.services.podcasts.follow(ui.podcast.feedOf(title, episodes: 3), CancellationToken());
  List<bool> played() => [for (final e in library.episodes(show.id)) e.played];

  /// Picks [label] in the show's menu.
  Future<void> pick(String label) async {
    await ui.click(find.descendant(of: find.byType(GlassIcon), matching: find.byTooltip('More')).hitTestable());
    final row = find.widgetWithText(MenuItemButton, label);
    await ui.until('the menu', () => row.evaluate().isNotEmpty);
    await ui.click(row);
  }

  /// Waits for the page to count [count] unplayed.
  Future<void> unplayed(int count) => ui.until(
    '$count unplayed',
    () => find.text(count == 0 ? 'Unplayed' : 'Unplayed · $count').hitTestable().evaluate().isNotEmpty,
  );

  await ui.until('its row', () => find.text(title).evaluate().isNotEmpty);
  await ui.sidebar(title);
  await unplayed(3);
  await pick('Mark all as played');
  await unplayed(0);
  expect(played(), [true, true, true]);

  await pick('Mark all as unplayed');
  await unplayed(3);
  expect(played(), [false, false, false]);

  // One played, one partway through, one not started.
  final [first, second, _] = library.episodes(show.id);
  library.setPlayed([first.id], true);
  await player.playEpisode(second);
  await ui.until('the episode playing', () => player.playing && !player.loading);
  await player.seek(place);
  await player.stop();
  await unplayed(2);
  await pick('Mark all as unplayed');
  await unplayed(3);
  expect(played(), [false, false, false]);
  expect([for (final e in library.episodes(show.id)) e.position], [Duration.zero, place, Duration.zero]);
  // And the window closes on the show's page.
});
