// On a Cloud plan the listener's devices are in step: the shows they follow
// and where they are in each of their episodes, but for the episode loaded,
// which stays where it is on each. Nothing is told of a show they only looked
// at.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show Podcast, PodcastEpisode;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'sync@example.com';
const _password = 'correct horse';

void main() => uiTest(
  'what the listener follows and where they are in it is the same on their devices',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000),
  (ui) async {
    final services = ui.services;
    final (library, player, podcasts, sync) = (services.library, services.player, services.podcasts, services.sync);
    final other = await ui.backend.device(email: _email, password: _password);
    // The show as the other device spells it.
    final feed = '${ui.podcast.feed}'.replaceFirst('localhost', 'LOCALHOST');
    int now() => DateTime.now().millisecondsSinceEpoch;
    EpisodeState at(Duration place) =>
      EpisodeState(show: feed, guid: '1', positionMs: place.inMilliseconds, played: false, playedAt: now());

    /// What the other device hears next. A hidden window draws no frames to
    /// wait for.
    Future<SyncResponse> heard(String what) async {
      final waited = Stopwatch()..start();
      while (waited.elapsed < const Duration(seconds: 30)) {
        final answer = await other.sync();
        if (answer.follows.isNotEmpty || answer.episodes.isNotEmpty) return answer;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      fail('Waited too long to hear $what');
    }

    Podcast? followed() => library.podcasts.where((p) => p.title == Podcasts.show).firstOrNull;
    PodcastEpisode episode() => library.episodes(followed()!.id).single;

    // Followed on this device before signing in, and on the other.
    final here = await podcasts.follow(ui.podcast.feedOf('Followed here'), CancellationToken());
    await other.sync(follows: [Follow(url: feed, changedAt: now())], episodes: [at(const Duration(minutes: 2))]);

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    expect((await heard('the show followed here')).follows.map((f) => f.url), [here.feedUrl]);
    await ui.until('the show followed there, and the place in it', () =>
      followed() != null && episode().position == const Duration(minutes: 2));

    // Listened to here, from there on.
    await player.playEpisode(episode());
    await ui.until('the episode playing', () => player.playing && !player.loading);
    expect(player.position, const Duration(minutes: 2));
    await player.seek(const Duration(minutes: 3));
    await player.pause();
    expect(
      (await heard('the place here')).episodes.map((e) => (e.show, e.positionMs)),
      [(feed, const Duration(minutes: 3).inMilliseconds)],
    );

    // And there: here the episode is loaded, and stays where it is until
    // another is.
    await other.sync(episodes: [at(const Duration(minutes: 5))]);
    await sync.sync();
    expect(player.position, const Duration(minutes: 3));
    expect(episode().position, const Duration(minutes: 3));
    await player.playEpisode(library.episodes(here.id).single);
    await ui.until('the place there', () => episode().position == const Duration(minutes: 5));
    await ui.until('the other episode playing', () => player.playing && !player.loading);
    await player.seek(const Duration(minutes: 1));
    await player.pause();
    expect((await heard('the place in the other')).episodes.map((e) => e.show), [here.feedUrl]);

    await other.sync(follows: [Follow(url: feed, changedAt: now(), removed: true)]);
    await sync.sync();
    await ui.until('the show unfollowed there to go', () => followed() == null);

    // The loaded episode's show, which stops it. Going away from the window
    // sends what changed.
    await podcasts.unfollow(here);
    await ui.until('its episode to go', () => player.current == null);
    [AppLifecycleState.inactive, AppLifecycleState.hidden].forEach(ui.tester.binding.handleAppLifecycleStateChanged);
    final gone = (await heard('the show unfollowed here')).follows.single;
    expect((gone.url, gone.removed), (here.feedUrl, true));
    [AppLifecycleState.inactive, AppLifecycleState.resumed].forEach(ui.tester.binding.handleAppLifecycleStateChanged);

    // Only looked at, it isn't in the library, nor is where they are in it
    // until they follow it.
    final elsewhere = ui.podcast.feedOf('Looked at');
    final looked = await podcasts.open(elsewhere, CancellationToken());
    await player.playEpisode(library.episodes(looked.id).single);
    await ui.until('the show looked at playing', () => player.playing && !player.loading);
    await player.seek(const Duration(minutes: 4));
    await player.stop();
    await sync.sync();
    final told = await other.sync();
    expect([...told.follows, ...told.episodes], isEmpty);
    await podcasts.follow(elsewhere, CancellationToken());
    final kept = await heard('the show followed since');
    expect(kept.follows.map((f) => f.url), [looked.feedUrl]);
    expect(kept.episodes.map((e) => (e.show, e.positionMs)), [(looked.feedUrl, const Duration(minutes: 4).inMilliseconds)]);
  },
);
