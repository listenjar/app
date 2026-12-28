// An iPhone suspends the app soon after the listener leaves it. Their RSS
// feeds get new episodes all the same: when iOS wakes the app, going on after
// iOS took the time back halfway, and when they open it, with nothing to tap.
// A sync they leave under way has iOS let it finish.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/net.dart' as net;
import 'package:desktop/schedule.dart' show WokenSchedule;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' as sync;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'rss-asleep@example.com';
const _password = 'correct horse';
const _playlist = 'PLrssasleepaaaaaa';

String _video(int n) => 'aasleep${'$n'.padLeft(4, '0')}';

/// The show once it put out [n] episodes.
Future<void> _publish(int n) =>
  const YouTube().playlist(_playlist, [for (var i = 1; i <= n; i++) (id: _video(i), title: 'Episode $i')]);

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'The morning show',
  createdAt: '2026-12-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
);

/// Waits until [done], at most half a minute: an app that's asleep draws no
/// frames to wait for.
Future<void> _asleepUntil(String what, bool Function() done) async {
  final waited = Stopwatch()..start();
  while (!done()) {
    if (waited.elapsed > const Duration(seconds: 30)) fail('Waited too long for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// iOS, as BackgroundRefresh.swift stands for it.
final class _Phone {
  _Phone(this._ui) {
    _messenger.setMockMethodCallHandler(_channel, (call) async {
      call.method == 'wake' ? wakesFor = (call.arguments as List).cast() : heard.add(call.method);
      return null;
    });
    addTearDown(() => _messenger.setMockMethodCallHandler(_channel, null));
  }

  final Ui _ui;
  static const _channel = MethodChannel('listenjar/refresh');
  TestDefaultBinaryMessenger get _messenger => _ui.tester.binding.defaultBinaryMessenger;

  /// What the app last asked to be woken for, and what else it asked.
  List<String>? wakesFor;
  final heard = <String>[];

  /// Tells the app to [method], until it answers.
  Future<void> tells(String method) async {
    final answer = await _messenger.handlePlatformMessage(_channel.name, _channel.codec.encodeMethodCall(MethodCall(method)), (_) {});
    _channel.codec.decodeEnvelope(answer!);
  }

  void leaves() => _goes(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
  void opens() => _goes(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
  void _goes(List<AppLifecycleState> states) => states.forEach(_ui.tester.binding.handleAppLifecycleStateChanged);
}

void main() => uiTest(
  'RSS feeds get new episodes while the phone has the app asleep, and as it’s opened',
  before: (backend) async {
    await _publish(1);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    // Nothing here gives up by itself: only iOS's word ends a wait.
    net.silence = const Duration(minutes: 5);
    final feeds = ui.services.feeds;
    final phone = _Phone(ui);
    await WokenSchedule().start(feeds, ui.services.podcasts);
    expect(phone.wakesFor, isEmpty, reason: 'nobody follows anything yet');

    Future<bool> up(int n) async => await ui.backend.audio(youTubeVideoUrl(_video(n))) != null;

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.heard('the first episode', () => up(1), (up) => up);
    await ui.until('the first sync to end', () => !feeds.syncing);
    expect(phone.wakesFor, ['refresh', 'sync']);

    // Woken right after a sync: nothing to do yet.
    phone.leaves();
    final checked = feeds.statusOf(_feed)!.checkedAt;
    await phone.tells('refresh');
    expect(feeds.statusOf(_feed)!.checkedAt, checked);
    expect(phone.heard, isEmpty, reason: 'nothing was under way to stay for');

    // Woken later: the new episode is up by the time iOS hears it's done.
    sync.fresh = Duration.zero;
    await _publish(2);
    await phone.tells('refresh');
    expect(await up(2), isTrue);

    // iOS takes the time back halfway through a download. The app lets go at
    // once, and the next time brings it up.
    await _publish(3);
    MediaNetwork.silent = 1;
    final cut = phone.tells('refresh');
    await _asleepUntil('the download to begin', () => MediaNetwork.silent == 0);
    expect(feeds.syncing, isTrue);
    await phone.tells('stop');
    await cut.timeout(const Duration(seconds: 10));
    expect(feeds.syncing, isFalse);
    expect(await up(3), isFalse);
    await phone.tells('refresh');
    expect(await up(3), isTrue);

    // Opened: nothing to tap.
    await _publish(4);
    phone.opens();
    await ui.heard('the new episode as the app opens', () => up(4), (up) => up);
    await ui.until('the sync to end', () => !feeds.syncing);

    // Left while it syncs: iOS is asked for time until it's done.
    await _publish(5);
    await ui.youtube.gate(_video(5), enabled: true);
    feeds.syncNow();
    await ui.until('the episode on its way', () => feeds.statusOf(_feed)!.videos.isNotEmpty);
    phone.leaves();
    await _asleepUntil('the app to ask iOS for time', () => phone.heard.isNotEmpty);
    expect(phone.heard, ['stay']);
    await ui.youtube.gate(_video(5), enabled: false);
    await _asleepUntil('the app to be done', () => phone.heard.length == 2);
    expect(phone.heard, ['stay', 'leave']);
    expect(await up(5), isTrue);
    phone.opens();
  },
);
