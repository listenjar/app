// YouTube refuses a playback client's media stream (HTTP 403): streaming
// falls back to the alternative client and plays on; when every client is
// refused, repeated range retries log the refusal once instead of flooding
// diagnostics. One refused midway loads again, and plays on if YouTube gives
// it by then.
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/youtube.dart' show MediaUnavailable, SourceRef, SourceRefKind;
import 'package:logging/logging.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _playlist = 'PLstreamfallback1';
const _midway = 'PLstreamfallback2';

Future<void> _publishMidway({required bool refused}) => const YouTube().listing(_midway, [
  {'id': 'fallback003', 'title': 'Refused midway', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'media_forbidden': refused},
]);

void main() => uiTest(
  'streaming falls back to TV when VISIONOS media is refused, and deduplicates persistent 403 logs',
  before: (_) async {
    await const YouTube().listing(_playlist, [
      {'id': 'fallback001', 'title': 'VisionOS refused', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'native_media_forbidden': true},
      {'id': 'fallback002', 'title': 'All refused', 'media_fixture': 'audio/rounded-fragment-times.mp4', 'media_forbidden': true},
    ]);
    await _publishMidway(refused: false);
  },
  (ui) async {
    final player = ui.services.player;
    final token = CancellationToken();

    Future<PodcastEpisode> video(String id) async {
      final link = parseYouTubeLink('https://www.youtube.com/watch?v=$id')!;
      final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
      final episode = await ui.services.podcasts.youtubeVideo(link, token, found: found);
      ui.services.library.setWatch(episode.podcastId, false);
      return episode;
    }

    final warnings = <LogRecord>[];
    final sub = Logger.root.onRecord.listen((r) {
      if (r.level >= Level.WARNING && r.error is MediaUnavailable) warnings.add(r);
    });
    addTearDown(sub.cancel);

    // VISIONOS media returns HTTP 403; renewal falls back to TV and streams cleanly.
    await player.playEpisode(await video('fallback001'));
    await ui.until('fallback video loaded', () => !player.loading && (player.prepared || player.problem != null));
    expect(player.problem, isNull);
    expect(player.playing, isTrue);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final ok = await (await client.getUrl(SilentSound.loaded.last)).close();
    expect(ok.statusCode, HttpStatus.ok);
    final bytes = await ok.fold(0, (read, chunk) => read + chunk.length);
    expect(bytes, ok.contentLength);
    expect(warnings, isEmpty, reason: 'recovered via TV fallback without warning');

    // When every client is refused, repeated libmpv range retries log MediaUnavailable once.
    await player.playEpisode(await video('fallback002'));
    await ui.until('refused video served', () => !player.loading && (player.prepared || player.problem != null));
    final served = SilentSound.loaded.last;
    for (var i = 0; i < 4; i++) {
      try {
        final response = await (await client.getUrl(served)).close();
        await response.drain<void>();
      } catch (_) {}
    }
    expect(warnings.length, 1, reason: 'persistent MediaUnavailable logs once across repeated range retries');

    // Refused while it plays: it loads again, once.
    await player.playEpisode(await video('fallback003'));
    await ui.until('the third video loaded', () => !player.loading && player.prepared);
    await _publishMidway(refused: true);
    final before = SilentSound.loaded.length;
    await expectLater(() async {
      final response = await (await client.getUrl(SilentSound.loaded.last)).close();
      await response.drain<void>();
    }(), throwsA(isA<HttpException>()));
    await _publishMidway(refused: false);
    SilentSound.fail();
    await ui.until('it loaded again', () => SilentSound.loaded.length > before && !player.loading && player.prepared);
    expect(player.problem, isNull);
    expect(player.playing, isTrue);
  },
);
