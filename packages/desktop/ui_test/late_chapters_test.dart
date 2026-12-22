// YouTube leaves a video's chapters out of some of its answers. A video that
// came without any is asked about again on a later play, and has its Chapters
// tab from then on; one that came with chapters is asked about once.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show Library, PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/youtube.dart' show SourceRef, SourceRefKind;

import 'harness/harness.dart';

const _playlist = 'PLlatechaptersaaa';

/// Its creator's chapters are in every answer.
const _creators = 'latechap001';

/// YouTube's own chapters are missing from the first answer.
const _late = 'latechap002';

/// Kept without chapters by a version of the app that never asked again.
const _before = 'latechap003';

/// The videos, where YouTube's answers have the chapters it made only once
/// they're [found].
Future<void> _videos({required bool found}) {
  const made = [{'start_ms': 0, 'title': 'The first wing'}, {'start_ms': 1000, 'title': 'The last dab'}];
  return const YouTube().listing(_playlist, [
    {
      'id': _creators,
      'title': 'With chapters from the start',
      'chapters': [{'start_ms': 0, 'title': 'Hello'}, {'start_ms': 1000, 'title': 'Goodbye'}],
    },
    for (final (id, title) in [(_late, 'With late chapters'), (_before, 'Kept without chapters')])
      {'id': id, 'title': title, if (found) 'auto_chapters': made},
  ]);
}

void main() => uiTest(
  'a YouTube video whose chapters came missing gets them on a later play',
  before: (_) => _videos(found: false),
  (ui) async {
    final library = ui.services.library;
    final player = ui.services.player;
    final token = CancellationToken();

    Future<PodcastEpisode> video(String id) async {
      final link = parseYouTubeLink('https://www.youtube.com/watch?v=$id')!;
      final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
      return ui.services.podcasts.youtubeVideo(link, token, found: found);
    }

    Future<void> play(PodcastEpisode episode) async {
      await player.stop();
      await ui.until('Now Playing closed', () => find.byType(NowPlaying).evaluate().isEmpty);
      await player.playEpisode(library.episode(episode.id)!);
      await ui.until('“${episode.title}” playing', () => player.playing && !player.loading);
    }

    // The watch page's requests, which are the ones that bring chapters.
    Future<int> asked(String id) async =>
      (await const YouTube().requests(id)).where((r) => r['path'] == '/youtubei/v1/next').length;
    void later() => library.database.execute(
      'update youtube_chapters set asked_at = asked_at - ?',
      [Library.noChaptersFor.inMilliseconds],
    );

    Finder inPlayer(String text) => find.descendant(of: find.byType(NowPlaying), matching: find.text(text));
    Future<void> showsChapter(String title) async {
      await ui.nowPlaying();
      await ui.until('the Chapters tab', () => inPlayer('Chapters').hitTestable().evaluate().isNotEmpty);
      await ui.click(inPlayer('Chapters').hitTestable());
      await ui.until('“$title” in the list', () => inPlayer(title).evaluate().isNotEmpty);
    }

    final creators = await video(_creators);
    await play(creators);
    await showsChapter('Goodbye');

    final late = await video(_late);
    await play(late);
    await ui.until('the answer without chapters', () => library.youtubeChapters(_late)?.isEmpty ?? false);
    await ui.nowPlaying();
    expect(inPlayer('Chapters'), findsNothing);
    // Played again right away, it isn't asked about again.
    await play(late);
    expect(player.chapters, isEmpty);

    await _videos(found: true);
    later();
    await play(late);
    await showsChapter('The last dab');
    expect(await asked(_late), 2, reason: 'on the first play and on the later one');

    // Chapters stay, however long ago they were asked for.
    later();
    await play(late);
    await showsChapter('The last dab');
    await play(creators);
    await showsChapter('Goodbye');
    expect(await asked(_late), 2);
    expect(await asked(_creators), 1);

    // What an earlier version kept has no time, and is asked about at once.
    library.database.execute("insert into youtube_chapters (video_id, chapters) values (?, '[]')", [_before]);
    await play(await video(_before));
    await showsChapter('The last dab');
  },
);
