// A YouTube video's picture stays on this device: watched and downloaded, all
// that goes to the Cloud is its sound. A right-click on one of its chapters
// shares it, by its Listenjar link or by YouTube's.
import 'dart:io';

import 'package:desktop/library.dart' show DownloadState;
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/uploads.dart' show NotAudio, UploadFile;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_picture.dart';

const _email = 'youtube-video@example.com';
const _password = 'correct horse';
/// The mock's videos with a picture start with d.
const _video = 'dvideo00001';
const _playlist = 'PLyoutubevideoaaa';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Seen here',
  createdAt: '2026-11-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf('Seen here', link: 'https://www.youtube.com/playlist?list=$_playlist')}',
);

void main() => uiTest(
  'a YouTube video is watched and downloaded here, and only its sound is uploaded',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: _video, title: 'Two seconds')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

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
    final id = ids().first;
    // Here already, so the download doesn't ask for them: the mock has none.
    library.keepYouTubeChapters(_video, const [(start: Duration.zero, title: 'Hello'), (start: Duration(seconds: 1), title: 'The second second')]);

    await player.playEpisode(library.episode(id)!);
    await ui.until('the video playing', () => player.playing && !player.loading);
    await ui.nowPlaying();
    await ui.until('the picture', () => ui.services.watch.picture != null);
    expect(ui.services.watch.choices.map((c) => c.lines), [1080, 720]);

    // A right-click on a chapter opens the sheet to share it, from its
    // start: there's no moment to choose.
    // Paused on the first, so only the list says the second.
    await player.pause();
    await player.seek(Duration.zero);
    await ui.until('the chapters', () => player.chapters.length == 2);
    final tab = find.descendant(of: find.byType(NowPlaying), matching: find.text('Chapters'));
    await ui.until('the Chapters tab', () => tab.evaluate().isNotEmpty);
    await ui.click(tab.first);
    final second = find.descendant(of: find.byType(NowPlaying), matching: find.text('The second second'));
    await ui.until('the chapter list', () => second.evaluate().isNotEmpty);
    await ui.tester.ensureVisible(second.first);
    await ui.tester.pump();
    await ui.tester.tap(second.first, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    final sheet = find.text('Share chapter').hitTestable();
    await ui.until('the sheet', () => sheet.evaluate().isNotEmpty && find.text('Copy link').hitTestable().evaluate().isNotEmpty);
    expect(player.position < const Duration(seconds: 1), isTrue, reason: 'sharing doesn’t go there');
    expect(find.textContaining('Start at'), findsNothing);
    // What's copied, as the system's clipboard would get it: the tests have
    // none of their own.
    String? copied;
    final messenger = ui.tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    await ui.click(find.text('Copy link').hitTestable());
    await ui.until('the link copied', () => copied != null);
    final link = Uri.parse(copied!);
    expect(link.path, '/podcasts/youtube/video/$_video');
    expect(link.queryParameters['t'], '1', reason: 'from the chapter’s start');
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);
    // The video's own link, from the same moment.
    copied = null;
    await ui.tester.tap(second.first, buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
    final youTube = find.text('Copy YouTube link').hitTestable();
    await ui.until('the sheet again', () => youTube.evaluate().isNotEmpty);
    await ui.click(youTube);
    await ui.until('the YouTube link copied', () => copied != null);
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    expect(copied, 'https://www.youtube.com/watch?v=$_video&t=1');
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);
    await player.play();

    // The top bar keeps Share on a wide window; Save/Add to podcast lives in More.
    expect(find.descendant(of: find.byType(NowPlaying), matching: find.byTooltip('Share')).hitTestable(), findsOneWidget);
    expect(find.descendant(of: find.byType(NowPlaying), matching: find.byTooltip('Keep this video')), findsNothing);

    final more = find.descendant(of: find.byType(NowPlaying), matching: find.byTooltip('More')).hitTestable();
    await ui.click(more);
    final download = find.widgetWithText(MenuItemButton, 'Download video');
    await ui.until('the menu', () => download.evaluate().isNotEmpty);
    expect(find.widgetWithText(MenuItemButton, 'Download audio'), findsOneWidget);
    expect(find.widgetWithText(MenuItemButton, 'Add to a podcast…'), findsOneWidget);
    expect(find.widgetWithText(MenuItemButton, 'Open on YouTube'), findsOneWidget);
    expect(find.widgetWithText(MenuItemButton, 'Share…'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Copy link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Copy YouTube link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Go to video'), findsNothing);

    // Curating opens the Save video picker sheet instead of dumping podcasts into More.
    library.createOwn('Curated Mix');
    await ui.click(find.widgetWithText(MenuItemButton, 'Add to a podcast…'));
    await ui.until('the Save video sheet', () => find.text('Save video').hitTestable().evaluate().isNotEmpty);
    expect(find.text('In your Library').hitTestable(), findsOneWidget);
    expect(find.text('Curated Mix').hitTestable(), findsOneWidget);
    expect(find.text('New podcast…').hitTestable(), findsOneWidget);
    await ui.click(find.text('Curated Mix').hitTestable());
    await ui.until('added to own podcast', () => library.episodes(library.podcasts.where((p) => p.title == 'Curated Mix').single.id).isNotEmpty);
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);

    // Reopening the Save video sheet shows the video is already in Curated Mix.
    await ui.click(more);
    await ui.until('the menu for Save check', () => find.widgetWithText(MenuItemButton, 'Add to a podcast…').evaluate().isNotEmpty);
    await ui.click(find.widgetWithText(MenuItemButton, 'Add to a podcast…'));
    await ui.until('Added badge in sheet', () => find.text('Added').hitTestable().evaluate().isNotEmpty);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the Save video sheet closed', () => find.text('Save video').evaluate().isEmpty);

    await ui.click(more);
    await ui.until('the menu again', () => download.evaluate().isNotEmpty);
    await ui.click(download);
    await ui.until('the download', () {
      final episode = library.episode(id)!;
      if (episode.downloadState == DownloadState.failed) fail('${episode.downloadError}');
      return episode.downloadState == DownloadState.done;
    });
    final episode = library.episode(id)!;
    final picture = library.videoFile(episode)!;
    final sound = library.downloadFile(episode)!;
    expect(_tracks(picture.readAsBytesSync()), ['vide']);
    expect(_tracks(sound.readAsBytesSync()), ['soun']);
    expect(library.downloadBytes(episode), picture.lengthSync() + sound.lengthSync(), reason: 'both count as storage');

    // Played from here from now on.
    await player.stop();
    await player.playEpisode(library.episode(id)!);
    await ui.until('the download playing', () => player.playing && !player.loading);
    await ui.until('its picture', () => SilentPicture.shown.lastOrNull?.url == picture.uri);

    final feeds = ui.services.feeds;
    await ui.until('the sync to end', () {
      final feed = feeds.feeds.where((f) => f.id == _feed.id).firstOrNull;
      final status = feed == null ? null : feeds.statusOf(feed);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return status?.added == 1;
    });
    expect(_tracks((await ui.backend.audio(youTubeVideoUrl(_video)))!), ['soun']);
    await expectLater(UploadFile.audio(picture, 'audio/mp4'), throwsA(isA<NotAudio>()), reason: 'not even as audio');

    await ui.services.downloads.delete(library.episode(id)!);
    expect(picture.existsSync() || sound.existsSync(), isFalse);
    expect(library.episode(id)!.videoPath, isNull);
    expect(Directory('${library.directory.path}/episodes').listSync(), isEmpty);

    // Go to the named show from Now Playing closes the player and opens the show.
    final curated = library.podcasts.where((p) => p.title == 'Curated Mix').single;
    await player.playEpisode(library.episodes(curated.id).first);
    await ui.until('curated episode playing', () => player.playing && !player.loading);
    if (find.byType(NowPlaying).evaluate().isEmpty) await ui.nowPlaying();
    await ui.click(more);
    final goShow = find.widgetWithText(MenuItemButton, 'Go to “Curated Mix”');
    await ui.until('named show row', () => goShow.evaluate().isNotEmpty);
    await ui.click(goShow);
    await ui.until('Now Playing closed for the show', () => find.byType(NowPlaying).evaluate().isEmpty);
    await ui.until('the show page', () => find.text('Curated Mix').hitTestable().evaluate().isNotEmpty);
  },
);

/// What each track of an MP4 holds (`soun`, `vide`).
List<String> _tracks(Uint8List file) {
  final data = ByteData.sublistView(file);
  List<String> walk(int at, int end) => [
    for (; at + 8 <= end; at += data.getUint32(at))
      ...switch (String.fromCharCodes(file, at + 4, at + 8)) {
        'moov' || 'trak' || 'mdia' => walk(at + 8, at + data.getUint32(at)),
        'hdlr' => [String.fromCharCodes(file, at + 16, at + 20)],
        _ => const <String>[],
      },
  ];
  return walk(0, file.length);
}
