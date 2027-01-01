// A playlist with something in it the app can't read yet still follows and
// refreshes, with the rest of its videos, and the report says what that was;
// one YouTube lists a message for in place of videos follows and refreshes
// empty, and that's no fault, nor is YouTube's server failing for a moment; a
// show unfollowed while YouTube answers lets go of the answer. What's
// reported says each thing once, and one YouTube refusal wherever it's met. A
// playlist of Shorts alone, which YouTube shows as a grid, is none of that, nor
// is what the app can't mend: a download YouTube refuses for a reason, which
// the listener is told, a gateway's error, and a check nobody passed.
import 'dart:convert';
import 'dart:io' show HttpStatus;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/backend/api.dart' show ApiStatusException;
import 'package:desktop/diagnostics.dart';
import 'package:desktop/faststart.dart' show NotRewritable;
import 'package:desktop/human_check.dart' show HumanCheckFailed;
import 'package:desktop/library.dart' show DownloadState;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/sound.dart' show SoundException;
import 'package:desktop/youtube.dart' show MediaUnavailable;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'harness/harness.dart';
import 'harness/sign_in.dart';

const _email = 'unread@example.com';
const _password = 'correct horse';
const _one = 'PLunreadoneaaaaaa';
const _two = 'PLunreadtwoaaaaaa';
const _emptied = 'PLunreademptiedaa';
const _shorts = 'UUSHunreadshorts00000000';

List<Map<String, Object?>> _videos(String n) => [
  {'id': 'unread${n}0003', 'title': 'After it $n', 'duration_seconds': 600},
  {'id': 'unread${n}0002', 'unknown_item': true},
  {'id': 'unread${n}0001', 'title': 'Before it $n', 'duration_seconds': 600},
];

void main() => uiTest(
  'a playlist with an item the app can’t read follows and refreshes, and is reported once',
  before: (backend) async {
    await const YouTube().listing(_one, _videos('1'));
    await const YouTube().listing(_two, _videos('2'));
    await const YouTube().listing(_emptied, [{'id': 'unreadmessage', 'message': true}]);
    await const YouTube().channel(
      'UC${_shorts.substring(4)}',
      handle: 'unreadshorts',
      name: 'In a minute',
      tabs: ['featured', 'shorts'],
      shorts: const [(id: 'unreadshrt2', title: 'The later Short'), (id: 'unreadshrt1', title: 'The first Short')],
    );
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;

    await ui.signIn(_email, _password);
    await ui.until('the plan', () => podcasts.paid() ?? false);

    final shows = <int>[];
    for (final (list, n) in const [(_one, '1'), (_two, '2')]) {
      final show = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$list')!, CancellationToken());
      shows.add(show.id);
      await ui.until('its episodes', () => library.podcast(show.id)?.refreshedAt != null || library.podcast(show.id)?.refreshError != null);
      expect(library.podcast(show.id)!.refreshError, isNull);
      expect({for (final e in library.episodes(show.id)) e.title}, {'After it $n', 'Before it $n'});
    }
    final emptied = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_emptied')!, CancellationToken());
    await ui.until('it refreshed', () => library.podcast(emptied.id)?.refreshedAt != null || library.podcast(emptied.id)?.refreshError != null);
    expect(library.podcast(emptied.id)!.refreshError, isNull);
    expect(library.episodes(emptied.id), isEmpty);

    final shorts = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_shorts')!, CancellationToken());
    await ui.until('its Shorts', () => library.podcast(shorts.id)?.refreshedAt != null || library.podcast(shorts.id)?.refreshError != null);
    expect(library.podcast(shorts.id)!.refreshError, isNull);
    expect({for (final e in library.episodes(shorts.id)) e.title}, {'The later Short', 'The first Short'});

    final reported = <Map<String, Object?>>[];
    Diagnostics(
      Uri.parse('https://kaput.example.com'),
      MockClient((request) async {
        reported.addAll(((jsonDecode(request.body) as Map)['errors'] as List).cast());
        return http.Response('', 204);
      }),
      allowed: () => true,
    ).start();

    for (final show in [...shows, emptied.id, shorts.id]) {
      await podcasts.refresh(library.podcast(show)!);
      expect(library.podcast(show)!.refreshError, isNull);
    }
    await const YouTube().listing(_one, [
      for (final video in _videos('1')) {...video, if (video['id'] == 'unread10003') 'live_offline': true},
    ]);
    final live = library.episodes(shows.first).firstWhere((e) => e.youtubeId == 'unread10003');
    await ui.services.downloads.download(live);
    await ui.until('its download refused', () => library.episode(live.id)!.downloadState == DownloadState.failed);
    expect(library.episode(live.id)!.downloadError, 'It’s live or yet to start, and plays here once it has ended');

    await const YouTube().listing(_one, _videos('1'), failPage: 0);
    await podcasts.refresh(library.podcast(shows.first)!);
    expect(library.podcast(shows.first)!.refreshError, contains('503'));
    Logger('player').warning('Playback failed', const MediaUnavailable(), StackTrace.current);
    Logger('stream').warning('Fetching a stream failed', const MediaUnavailable(), StackTrace.current);
    Logger('sound').warning('Load failed', const SoundException('interrupted'), StackTrace.current);
    Logger('account').warning('Sign-in failed', const ApiStatusException(HttpStatus.gatewayTimeout), StackTrace.current);
    Logger('youtube').warning('Search failed', const InnertubeError('fetch', null, cause: HumanCheckFailed()), StackTrace.current);
    Logger('sync').warning('Syncing failed', const NotRewritable('FormatException: truncated moov box'), StackTrace.current);

    // Unfollowed while YouTube answers: nothing of the answer is kept.
    const youtube = YouTube();
    await youtube.gate('$_two:0', enabled: true);
    addTearDown(() => youtube.gate('$_two:0', enabled: false));
    final asked = (await youtube.requests(_two)).length;
    final refreshing = podcasts.refresh(library.podcast(shows.last)!);
    await ui.heard('YouTube to be asked', () => youtube.requests(_two), (r) => r.length > asked);
    await podcasts.unfollow(library.podcast(shows.last)!);
    await youtube.gate('$_two:0', enabled: false);
    await refreshing;
    expect(library.podcast(shows.last), isNull);

    await ui.until('the report', () => reported.isNotEmpty);
    expect([for (final e in reported) (e['type'], e['place'], e['message'], (e['context'] as Map?)?['where'])], unorderedEquals([
      ('UnreadItem', 'youtube: Left items out of a playlist', startsWith('YouTube listed something Listenjar can’t read yet: '), isNull),
      ('MediaUnavailable', 'youtube: Refused', 'YouTube refused the media stream', 'player: Playback failed'),
      ('NotRewritable', 'sync: Syncing failed', endsWith('FormatException: truncated moov box'), isNull),
    ].map((e) => isA<(Object?, Object?, Object?, Object?)>()
        .having((r) => r.$1, 'type', e.$1)
        .having((r) => r.$2, 'place', e.$2)
        .having((r) => r.$3, 'message', e.$3)
        .having((r) => r.$4, 'where', e.$4))));
    debugPrint('reported: ${[for (final e in reported) e['message']]}');
  },
);
