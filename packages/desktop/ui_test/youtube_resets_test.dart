// A network that resets connections to YouTube's media servers, or lets them
// open and says nothing over them, as some do now and then: the sound reads
// on, all of it, and soon.
import 'dart:io';

import 'package:desktop/net.dart' show silence;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

/// The mock's videos with a picture start with d.
const _video = 'dvideo00002';

void main() => uiTest('a YouTube video plays through connections that are reset or silent', (ui) async {
  final field = find.byType(TextField).hitTestable();
  await ui.sidebar(Section.search.label);
  await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=$_video');
  final found = find.byType(ResultRow).hitTestable();
  await ui.until('the video', () => found.evaluate().isNotEmpty);
  await ui.hold(found.first);
  final row = find.widgetWithText(MenuItemButton, 'Add to Library');
  await ui.until('the menu', () => row.evaluate().isNotEmpty);
  await ui.click(row);

  final library = ui.services.library;
  final player = ui.services.player;
  Iterable<int> ids() => [
    for (final show in library.podcasts)
      for (final e in library.episodes(show.id)) if (e.youtubeId == _video) e.id,
  ];
  await ui.until('the video in the library', () => ids().isNotEmpty);
  // Listened to: the picture's connections stay out of it.
  final episode = library.episode(ids().first)!;
  library.setWatch(episode.podcastId, false);

  // Past the request for its size, which loading tries again.
  MediaNetwork.passes = 1;
  MediaNetwork.resets = 3;
  await player.playEpisode(episode);
  await ui.until('the video playing', () => player.playing && !player.loading);

  // What libmpv would read.
  Future<void> reads() async {
    final client = HttpClient();
    final response = await (await client.getUrl(SilentSound.loaded.last)).close();
    expect(response.statusCode, HttpStatus.ok);
    final read = await response.fold(0, (read, chunk) => read + chunk.length);
    client.close(force: true);
    expect(read, response.contentLength);
  }

  await reads();
  expect(MediaNetwork.resets, 0, reason: 'all of them happened');

  // Played afresh over new connections, one of which says nothing: what was
  // asked over it is asked over another long before it's given up on.
  await player.stop();
  await player.wake();
  MediaNetwork.passes = 1;
  MediaNetwork.silent = 1;
  final waited = Stopwatch()..start();
  await player.playEpisode(episode);
  await ui.until('the video playing again', () => player.playing && !player.loading);
  await reads();
  expect(MediaNetwork.silent, 0, reason: 'it happened');
  expect(waited.elapsed, lessThan(silence ~/ 2));
});
