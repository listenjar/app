// Signing out asks first, then empties the library on this device: the shows
// followed and only looked at, a video added alone, where the listener is in
// them, Up Next, what plays and the downloads. Settings stay. Nothing tells the server they let
// go of anything, so on a plan their shows and places come back when they sign
// in again.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show DownloadState, PodcastEpisode;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'sign-out@example.com';
const _password = 'correct horse';
const _followed = 'Followed before signing out';
const _lookedAt = 'Looked at before signing out';
const _video = 'asignout001';

void main() => uiTest(
  'signing out empties the library here, and signing in brings the shows back',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid),
  (ui) async {
    final services = ui.services;
    final (account, library, player, podcasts, downloads) =
      (services.account, services.library, services.player, services.podcasts, services.downloads);
    final other = await ui.backend.device(email: _email, password: _password);
    final field = find.byType(TextField).hitTestable();
    bool said(String text) => find.textContaining(text).evaluate().isNotEmpty;
    Finder asked(String button) => find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, button));

    Future<void> signIn() async {
      await ui.settings(SettingsPane.account);
      await ui.until('the form', () => field.evaluate().length == 2);
      await ui.tester.enterText(field.first, _email);
      await ui.tester.enterText(field.last, _password);
      await ui.tester.pump();
      await ui.click(find.widgetWithText(TextButton, 'Sign in'));
      await ui.until('signed in', () => account.user != null);
    }

    await player.setSpeed(1.5);
    await signIn();
    final feed = ui.podcast.feedOf(_followed);
    final show = await podcasts.follow(feed, CancellationToken());
    final episode = library.episodes(show.id).single;
    await ui.heard('the show followed', other.sync, (answer) => answer.follows.isNotEmpty);

    // A YouTube video, downloaded: in the app, where a feed's file is the
    // system's to download.
    await ui.sidebar(Section.search.label);
    await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=$_video');
    final found = find.byType(ResultRow).hitTestable();
    await ui.until('the video', () => found.evaluate().isNotEmpty);
    await ui.hold(found.first);
    final add = find.widgetWithText(MenuItemButton, 'Add to Library');
    await ui.until('the menu', () => add.evaluate().isNotEmpty);
    await ui.click(add);
    PodcastEpisode? video() => [
      for (final show in library.podcasts)
        for (final e in library.episodes(show.id)) if (e.youtubeId == _video) e,
    ].firstOrNull;
    await ui.until('the video in the library', () => video() != null);
    // Here already, so the download doesn't ask for them: the mock has none.
    library.keepYouTubeChapters(_video, const []);
    await downloads.download(video()!);
    await ui.until('the download', () {
      final now = video()!;
      if (now.downloadState == DownloadState.failed) fail('${now.downloadError}');
      return now.downloadState == DownloadState.done;
    });
    final file = library.stored(video()!.downloadPath!);
    expect(await file.exists(), isTrue);
    final looked = await podcasts.open(ui.podcast.feedOf(_lookedAt), CancellationToken());
    library.playLast([library.episodes(looked.id).single.id]);
    await player.playEpisode(episode);
    await ui.until('the episode playing', () => player.playing && !player.loading);
    await player.seek(const Duration(minutes: 2));
    await player.pause();
    await ui.heard('the place', other.sync, (answer) => answer.episodes.isNotEmpty);

    // Asked first, and kept on Cancel. The note of the video added covers
    // the sidebar's Settings till it's gone.
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);
    await ui.settings(SettingsPane.account);
    await ui.click(find.widgetWithText(TextButton, 'Sign out…'));
    await ui.until('the question', () => said('Sign out of Listenjar?'));
    expect(said('come back when you sign in again'), isTrue);
    await ui.click(asked('Cancel'));
    expect(account.user, isNotNull);
    expect(library.podcasts, hasLength(2));

    await ui.click(find.widgetWithText(TextButton, 'Sign out…'));
    await ui.until('the question', () => said('Sign out of Listenjar?'));
    await ui.click(asked('Sign out'));
    await ui.until('signed out', () => field.evaluate().length == 2);
    await ui.until('the library empty', () =>
      library.podcasts.isEmpty && library.queue.isEmpty && player.current == null && library.downloads().isEmpty);
    expect(library.podcast(looked.id), isNull);
    // Its files go right after it.
    await ui.until('the download gone', () => !file.existsSync());
    expect(library.settings.speed, 1.5);
    expect(find.text(_followed), findsNothing);
    // Nothing was let go of on the server.
    expect((await other.sync()).follows, isEmpty);

    await signIn();
    await ui.until('the show back, and the place in it', () => switch (library.podcastByUrl('$feed')) {
      final back? => library.episodes(back.id).single.position == const Duration(minutes: 2),
      null => false,
    });
  },
);
