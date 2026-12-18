// An episode the app puts in the listener's RSS feed is their use of it that
// day, as the app in front of them is, or an episode playing: a day its
// window stays closed and it syncs from the tray counts all the same, once.
import 'dart:async';

import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _client = 'synced';
const _email = 'synced@example.com';
const _password = 'correct horse';
const _playlist = 'PLsyncedtraysyncaa';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Synced from the tray',
  createdAt: '2026-12-03T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
);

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

/// Waits for [done], at most half a minute. A hidden window draws no frames
/// to pump.
Future<void> _until(String what, FutureOr<bool> Function() done) async {
  final waited = Stopwatch()..start();
  while (!await done()) {
    if (waited.elapsed > const Duration(seconds: 30)) fail('Waited too long for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// The playlist's videos, newest first, of the [count] there are.
Future<void> _videos(int count) => const YouTube().playlist(_playlist, [
  for (var n = count; n >= 1; n--) (id: 'asyncedtr0$n', title: 'Video $n'),
]);

void main() => uiTest(
  'an episode put in the listener’s RSS feed with the window closed counts the day, once',
  before: (backend) async {
    await _clocks(DateTime.utc(2026, 12, 18, 12));
    await _videos(1);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  counted: (client: _client, asks: false),
  clock: (now: _now, every: const Duration(milliseconds: 50)),
  (ui) async {
    final (analytics, feeds) = (ui.services.analytics, ui.services.feeds);
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('its one video uploaded', () => feeds.feeds.where((f) => f.id == _feed.id).map(feeds.statusOf).firstOrNull?.added == 1);
    final first = await ui.heard('the first day counted', () => told(_client), (t) => t.events.length >= 2);
    expect([for (final e in first.events) (e.name, _day(e.time))], [
      ('app_opened', '2026-12-18'),
      ('episode_synced', '2026-12-18'),
    ]);

    // The next day its window is closed, and it syncs from the tray. A sync
    // asked for while a pass runs is that pass: the one signing in started
    // ends first.
    await feeds.sync();
    [AppLifecycleState.inactive, AppLifecycleState.hidden].forEach(ui.tester.binding.handleAppLifecycleStateChanged);
    await _clocks(DateTime.utc(2026, 12, 19, 12));
    await _videos(2);
    await feeds.sync();
    await _until('the next day counted', () async => (await told(_client)).events.length >= 3);

    // And syncs again that day.
    await _videos(3);
    await feeds.sync();
    await _until('all sent', () => analytics.state['waiting'] == 0);
    expect([for (final e in (await told(_client)).events.skip(2)) (e.name, _day(e.time))], [
      ('episode_synced', '2026-12-19'),
    ], reason: 'the sync alone, once a day');
    expect(feeds.feeds.where((f) => f.id == _feed.id).map(feeds.statusOf).single?.added, 1, reason: 'the last pass added the third video');
  },
);
