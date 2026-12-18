// Whoever keeps the app in front and keeps playing past midnight UTC is
// counted on the new day too, as soon as it begins, and once.
import 'package:cancellation_token/cancellation_token.dart';

import 'harness/harness.dart';

const _client = 'midnight';

/// This device's clock, as far from the machine's as the test last set it.
var _ahead = Duration.zero;
DateTime _now() => DateTime.now().add(_ahead);

/// Sets duckfunnel's clock, then this device's, to [to]: the server's day is
/// the one counted.
Future<void> _clocks(DateTime to) async {
  await duckfunnelClock(_client, to);
  _ahead = to.difference(DateTime.now());
}

String _day(String? time) => DateTime.parse(time!).toUtc().toIso8601String().substring(0, 10);

void main() => uiTest(
  'a day that begins while the app is in front and playing counts it once',
  before: (_) => _clocks(DateTime.utc(2026, 12, 18, 23, 59)),
  counted: (client: _client, asks: false),
  clock: (now: _now, every: const Duration(milliseconds: 50)),
  (ui) async {
    final player = ui.services.player;
    await ui.heard('it opened', () => told(_client), (t) => t.events.isNotEmpty);
    final show = await ui.services.podcasts.follow(ui.podcast.feedOf('Midnight'), CancellationToken());
    await player.playEpisode(ui.services.library.episodes(show.id).single);
    await ui.until('it playing', () => player.advancing);
    final before = await ui.heard('the day counted', () => told(_client), (t) => t.events.length >= 2);
    expect([for (final e in before.events) (e.name, _day(e.time))], [
      ('app_opened', '2026-12-18'),
      ('episode_played', '2026-12-18'),
    ]);

    await _clocks(DateTime.utc(2026, 12, 19, 0, 0, 5));
    final after = await ui.heard('the next day counted', () => told(_client), (t) => t.events.length >= 4);
    expect([for (final e in after.events.skip(2)) (e.name, _day(e.time))], [
      ('app_opened', '2026-12-19'),
      ('episode_played', '2026-12-19'),
    ]);

    // A minute on, it says it's in use; what that minute counted, nothing,
    // has gone by the time it's all sent.
    await _clocks(DateTime.utc(2026, 12, 19, 0, 1, 5));
    await ui.heard('a minute later', () => told(_client), (t) => t.online.length > after.online.length);
    await ui.until('all sent', () => ui.services.analytics.state['waiting'] == 0);
    expect((await told(_client)).events, hasLength(4), reason: 'once a day');
    expect(player.advancing, isTrue);
  },
);
