// YouTube takes against a session and asks it to sign in to confirm it's not
// a bot, every time, while another session from the same address plays. The
// app starts over as someone new and the video plays; a check that meets
// the new session too is said, not tried around again and again.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show FeedPhase, FeedSync;
import 'package:desktop/youtube.dart' show SignInRequired, SourceRef, SourceRefKind;
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _email = 'botcheck@example.com';
const _password = 'correct horse';
const _playlist = 'PLbotcheckedaaaaa';
const _syncPlaylist = 'PLbotchecksyncaaa';
const _syncVideos = ['botsync0001', 'botsync0002', 'botsync0003', 'botsync0004', 'botsync0005'];

final _syncFeed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_syncPlaylist'),
  title: 'Bot-checked sync',
  createdAt: '2026-12-03T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_syncPlaylist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_syncPlaylist'),
);

void main() => uiTest(
  'a video YouTube bot-checks this session for plays as a new session, and a persistent bot check stops Cloud sync',
  before: (backend) async {
    const youtube = YouTube();
    await youtube.listing(_playlist, [
      {'id': 'botcheck001', 'title': 'Checked once', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'first_visitor_bot_checked': true},
      {'id': 'botcheck002', 'title': 'Checked again', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'first_visitor_bot_checked': true},
    ]);
    await youtube.listing(_syncPlaylist, [
      for (final id in _syncVideos) {'id': id, 'title': 'Checked $id', 'login_required': true},
    ]);
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [_syncFeed],
    );
  },
  (ui) async {
    final player = ui.services.player;
    final token = CancellationToken();
    const youtube = YouTube();

    Future<PodcastEpisode> video(String id) async {
      final link = parseYouTubeLink('https://www.youtube.com/watch?v=$id')!;
      // As Search does with a link.
      final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
      final episode = await ui.services.podcasts.youtubeVideo(link, token, found: found);
      ui.services.library.setWatch(episode.podcastId, false);
      return episode;
    }

    final runtimeFaults = <LogRecord>[];
    final sub = Logger.root.onRecord.listen((r) {
      if (r.level >= Level.WARNING && r.error is InnertubeError) runtimeFaults.add(r);
    });
    addTearDown(sub.cancel);

    // Hold a playlist refresh in flight on the initial runtime while a
    // concurrent playback hits a bot-check and renews the session (as happens
    // at launch when startup refreshes overlap with playback/transcripts).
    await youtube.gate('$_playlist:0', enabled: true);
    addTearDown(() => youtube.gate('$_playlist:0', enabled: false));
    final session = await ui.services.youtube.session(token);
    final refresh = session.snapshot(
      const SourceRef(SourceRefKind.playlist, _playlist, 'https://www.youtube.com/playlist?list=$_playlist'),
      token,
    );
    var browseInFlight = false;
    var checking = false;
    await ui.until('the playlist browse to reach YouTube', () {
      if (!browseInFlight && !checking) {
        checking = true;
        unawaited(youtube.requests(_playlist).then((reqs) {
          if (reqs.isNotEmpty) browseInFlight = true;
        }).whenComplete(() => checking = false));
      }
      return browseInFlight;
    });

    // Play directly from a known YouTube video so Player and Transcripts both
    // hit the bot-checked initial session at the same time: renewing it must
    // not kill the sibling lookup with "YouTube runtime stopped" or pass the
    // in-flight browse's handle to the new runtime ("Released YouTube.js object").
    final show = ui.services.library.addYouTubeVideo(
      videoId: 'botcheck001',
      title: 'Checked once',
      channel: 'Test',
      artworkUrl: null,
      duration: null,
      description: '',
      publishedAt: null,
    );
    final episode = ui.services.library.episodes(show.id).single;
    ui.services.library.setWatch(episode.podcastId, false);

    // The session the app started with is the one checked.
    await player.playEpisode(episode);
    await ui.until('it to load or fail', () => !player.loading && (player.prepared || player.problem != null));
    expect(player.problem, isNull);
    expect(player.playing, isTrue);
    expect(SilentSound.loaded, isNotEmpty);

    // Release the held browse after renewal replaced the runtime: Playlist.create
    // must still finish cleanly on the runtime that owns its ApiResponse handle.
    await youtube.gate('$_playlist:0', enabled: false);
    final snapshot = await refresh;
    expect(snapshot.videos.map((v) => v.id), ['botcheck001', 'botcheck002']);
    expect(await youtube.requests(_playlist), hasLength(1));
    expect(runtimeFaults, isEmpty);

    // The new session is the first to ask for this one, so it's checked, and
    // so soon after the last the app says so.
    await expectLater(video('botcheck002'), throwsA(isA<SignInRequired>()));

    // A persistent bot check stops Cloud sync right away instead of hammering
    // YouTube for every remaining video in the feed.
    final syncBotChecks = <LogRecord>[];
    final syncSub = Logger.root.onRecord.listen((r) {
      if (r.loggerName == 'sync' && r.level >= Level.WARNING && r.error is SignInRequired) syncBotChecks.add(r);
    });
    addTearDown(syncSub.cancel);

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    // The video plays on, and the mini player floats over the page's end,
    // where the password is: the listener scrolls down to the form.
    await ui.until('the form', () => find.byType(TextField).evaluate().length == 2);
    await ui.tester.ensureVisible(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the form in view', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    FeedSync? syncStatus() => feeds.feeds.where((f) => f.id == _syncFeed.id).map(feeds.statusOf).firstOrNull;
    await ui.until('sync to stop on the bot check', () => syncStatus()?.phase == FeedPhase.failed);
    expect(syncStatus()!.error, isA<SignInRequired>().having((e) => e.botCheck, 'botCheck', isTrue));
    expect(syncBotChecks, hasLength(1));
    expect(await youtube.requests('botsync0004'), isEmpty);
    expect(await youtube.requests('botsync0005'), isEmpty);
  },
);
