// An event duckfunnel won't take, as one it doesn't know yet, is dropped
// alone: what went with it is kept.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _client = 'refused';

void main() => uiTest(
  'an event refused is dropped alone',
  before: (_) => refuseEvents(_client, ['episode_played']),
  counted: (client: _client, asks: true),
  (ui) async {
    final analytics = ui.services.analytics;
    final player = ui.services.player;
    final allow = find.widgetWithText(TextButton, 'Share usage').hitTestable();
    await ui.until('the question', () => allow.evaluate().isNotEmpty);
    final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Refused'), CancellationToken());
    await player.playEpisode(ui.services.library.episodes(show.id).single);
    await ui.until('it playing', () => player.advancing);

    // Opened and playing, counted at once, go at once.
    await ui.click(allow);
    await ui.heard('what it took', () => told(_client), (t) => t.events.isNotEmpty);
    await ui.until('all sent', () => analytics.state['waiting'] == 0);
    expect([for (final e in (await told(_client)).events) (e.name, e.install)], [('app_opened', analytics.install)]);
  },
);
