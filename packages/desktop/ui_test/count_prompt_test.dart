// Where the law wants it asked, nothing is counted until the listener allows
// it, and what was told is deleted once they no longer do.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'dart:convert';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _client = 'asked';

void main() => uiTest('use is counted once allowed, and deleted once it’s not', counted: (client: _client, asks: true), (ui) async {
  final analytics = ui.services.analytics;
  final player = ui.services.player;
  final question = find.text('Help make Listenjar better').hitTestable();
  Finder answer(String label) => find.widgetWithText(TextButton, label).hitTestable();
  await ui.until('the question', () => question.evaluate().isNotEmpty);

  final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Counted'), CancellationToken());
  await player.playEpisode(ui.services.library.episodes(show.id).single);
  await ui.until('it playing', () => player.advancing);
  expect(ui.tester.getSize(answer('No thanks')), ui.tester.getSize(answer('Share usage')), reason: 'either answer is as easy');
  expect(analytics.install, isNull);

  await ui.click(answer('Share usage'));
  await ui.until('it allowed', () => question.evaluate().isEmpty && analytics.install != null);
  final install = analytics.install!;
  final counted = await ui.heard('what was counted', () => told(_client), (t) => t.events.length >= 2 && t.online.isNotEmpty);
  expect([for (final e in counted.events) (e.name, e.install, e.os?.value)], [
    ('app_opened', install, 'macos'),
    ('episode_played', install, 'macos'),
  ], reason: 'nothing from before it was allowed');
  expect(counted.events.last.properties, {'kind': 'podcast', 'downloaded': false});
  expect(counted.online.single.install, install);
  for (final secret in ['Counted', ui.podcast.audio.host, ui.podcast.audio.path]) {
    expect(jsonEncode(counted.events), isNot(contains(secret)));
  }

  await ui.settings(SettingsPane.privacy);
  await ui.click(find.text('Share usage'));
  expect(analytics.install, isNull);
  await ui.heard('it deleted', () => told(_client), (t) => t.forgotten.map((f) => f.install).contains(install));

  await ui.click(find.text('Share usage'));
  await ui.until('it on again', () => analytics.install != null);
  expect(analytics.install, isNot(install));
  await ui.heard('it counted again', () => told(_client), (t) => t.events.any((e) => e.install == analytics.install));
});

