// A live stream that ended moments ago, which YouTube hasn't processed yet,
// has no length to ask ranges of: it plays from its numbered segments, as an
// mpv timeline served here, and downloading it waits for YouTube to finish.
import 'dart:convert';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/downloads.dart' show processingNote;
import 'package:desktop/library.dart' show DownloadState;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/youtube.dart' show SourceRef, SourceRefKind;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _email = 'postlive@example.com';
const _password = 'correct horse';
const _playlist = 'PLpostlivestream1';
const _video = 'postlive001';

void main() => uiTest(
  'a live stream that just ended plays from its segments, and its download waits for YouTube',
  before: (backend) async {
    await const YouTube().listing(_playlist, [
      {'id': _video, 'title': 'Just ended', 'post_live': true},
    ]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000);
  },
  (ui) async {
    final library = ui.services.library;
    final player = ui.services.player;
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    final token = CancellationToken();
    final link = parseYouTubeLink('https://www.youtube.com/watch?v=$_video')!;
    final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
    final episode = await ui.services.podcasts.youtubeVideo(link, token, found: found, follow: true);
    library.setWatch(episode.podcastId, false);

    await player.playEpisode(episode);
    await ui.until('the stream loaded', () => !player.loading && (player.prepared || player.problem != null));
    expect(player.problem, isNull);
    expect(player.playing, isTrue);

    // The mock's recording is three fragments, so three segments, each a
    // whole MP4 of its own.
    final served = SilentSound.loaded.last;
    expect(served.path, '/timeline.edl');
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final listed = await (await client.getUrl(served)).close();
    expect(listed.statusCode, HttpStatus.ok);
    final lines = const LineSplitter().convert(await listed.transform(utf8.decoder).join());
    expect(lines.take(2), ['# mpv EDL v0', '!mp4_dash']);
    final entry = RegExp(r'^%(\d+)%(.+),length=([\d.]+)$');
    final parts = [for (final line in lines.skip(2)) entry.firstMatch(line) ?? fail('not an entry: $line')];
    final segments = [for (final p in parts) Uri.parse(p[2]!)];
    expect([for (final s in segments) s.path], ['/seg/0.mp4', '/seg/1.mp4', '/seg/2.mp4']);
    for (final (i, p) in parts.indexed) {
      expect(int.parse(p[1]!), p[2]!.length, reason: 'segment $i');
      expect(double.parse(p[3]!), greaterThan(0), reason: 'segment $i');
    }
    for (final segment in segments) {
      final response = await (await client.getUrl(segment)).close();
      expect(response.statusCode, HttpStatus.ok, reason: '$segment');
      final bytes = await response.fold(<int>[], (all, chunk) => all..addAll(chunk));
      expect(ascii.decode(bytes.sublist(4, 8)), 'ftyp', reason: '$segment');
    }
    // A range of one comes from the segment fetched whole.
    final ranged = await (await client.getUrl(segments.last)..headers.set(HttpHeaders.rangeHeader, 'bytes=0-99')).close();
    expect(ranged.statusCode, HttpStatus.partialContent);
    expect(await ranged.fold(0, (read, chunk) => read + chunk.length), 100);

    await ui.services.downloads.download(library.episode(episode.id)!);
    await ui.until('the download waiting for YouTube', () {
      final now = library.episode(episode.id)!;
      if (now.downloadState == DownloadState.failed) fail('${now.downloadError}');
      return now.downloadState == DownloadState.queued && now.downloadError == processingNote;
    });
  },
);
