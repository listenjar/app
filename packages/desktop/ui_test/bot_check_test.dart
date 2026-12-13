// YouTube takes against a session and asks it to sign in to confirm it's not
// a bot, every time, while another session from the same address plays. The
// app starts over as someone new and the video plays; a check that meets
// the new session too is said, not tried around again and again.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/youtube.dart' show SignInRequired, SourceRef, SourceRefKind;

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _playlist = 'PLbotcheckedaaaaa';

void main() => uiTest(
  'a video YouTube bot-checks this session for plays as a new session',
  before: (_) => const YouTube().listing(_playlist, [
    {'id': 'botcheck001', 'title': 'Checked once', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'first_visitor_bot_checked': true},
    {'id': 'botcheck002', 'title': 'Checked again', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'first_visitor_bot_checked': true},
  ]),
  (ui) async {
    final player = ui.services.player;
    final token = CancellationToken();

    Future<PodcastEpisode> video(String id) async {
      final link = parseYouTubeLink('https://www.youtube.com/watch?v=$id')!;
      // As Search does with a link.
      final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
      final episode = await ui.services.podcasts.youtubeVideo(link, token, found: found);
      ui.services.library.setWatch(episode.podcastId, false);
      return episode;
    }

    // The session the app started with is the one checked.
    await player.playEpisode(await video('botcheck001'));
    await ui.until('it to load or fail', () => !player.loading && (player.prepared || player.problem != null));
    expect(player.problem, isNull);
    expect(player.playing, isTrue);
    expect(SilentSound.loaded, isNotEmpty);

    // The new session is the first to ask for this one, so it's checked, and
    // so soon after the last the app says so.
    await expectLater(video('botcheck002'), throwsA(isA<SignInRequired>()));
  },
);
