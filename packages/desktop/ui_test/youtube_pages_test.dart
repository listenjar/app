// All of YouTube leads on: a shared video opens its page, a short link to it
// too, that its channel's, whose tabs list its videos, Shorts, live streams
// and playlists, and a playlist leads back to its channel. Live streams open,
// and wait.
import 'dart:io';

import 'package:desktop/channel_tabs.dart' show ChannelTabBar;
import 'package:desktop/library.dart' show Podcast, PodcastKind;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shared_links.dart' show openLink;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sleeve.dart' show PlayPill, SleeveLink;
import 'package:desktop/ui.dart' show EpisodeRow, EpisodeSheet, LiveTag, OpenOnYouTube, PlayButton;
import 'package:desktop/video_page.dart' show VideoSleeve;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _channel = (id: 'UCyoutubepagesaaaaaaaaaa', name: 'Quiet Rooms');
const _owner = {'id': 'UCyoutubepagesaaaaaaaaaa', 'name': 'Quiet Rooms'};
final _rest = _channel.id.substring(2);

/// A link, served here, that redirects to a page whose refresh sends a
/// browser on to [to]: t.co's, as it answers a browser.
Future<Uri> _shortLink(String to) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => server.close(force: true));
  server.listen((request) async {
    final response = request.response;
    if (request.uri.path == '/short') {
      await response.redirect(Uri(path: '/page'), status: HttpStatus.movedPermanently);
      return;
    }
    response
      ..headers.contentType = ContentType.html
      ..write('<head><noscript><META http-equiv="refresh" content="0;URL=$to"></noscript><title>$to</title></head>');
    await response.close();
  });
  return Uri.http('127.0.0.1:${server.port}', '/short');
}

Map<String, Object?> _video(String id, String title, {bool live = false, bool upcoming = false}) => {
  'id': id,
  'title': title,
  'owner': _owner,
  'duration_seconds': 600,
  'description': 'What $title is about',
  if (live) 'live': true,
  if (upcoming) ...{'upcoming': true, 'live_offline': true},
};

void main() => uiTest(
  'a shared video leads to its channel, its tabs and its playlists, and back',
  before: (backend) async {
    const youtube = YouTube();
    final videos = [_video('pagesvideo1', 'A long sit'), _video('pagesvideo2', 'A short walk')];
    final streams = [_video('pageslive01', 'Sitting now', live: true), _video('pagessoon01', 'Sitting soon', upcoming: true)];
    await youtube.listing('UULF$_rest', videos);
    await youtube.listing('UULV$_rest', streams);
    await youtube.listing('UU$_rest', [streams.first, ...videos, {'id': 'pagesshort1', 'title': 'In a minute', 'duration_seconds': 40}]);
    await youtube.listing('PLyoutubepagespod', videos, title: 'The sitting podcast', owner: _channel);
    await youtube.listing('PLyoutubepageslst', [videos.last], title: 'Walks', owner: _channel);
    for (final (id, title) in const [('PLyoutubepagesalb', 'Quiet songs'), ('PLyoutubepagesep1', 'Quieter songs')]) {
      await youtube.listing(id, videos, title: title, artist: _channel);
    }
    await youtube.channel(
      _channel.id,
      handle: 'quietrooms',
      name: _channel.name,
      tabs: ['featured', 'videos', 'shorts', 'streams', 'playlists', 'podcasts', 'releases'],
      releases: const [(id: 'PLyoutubepagesalb', title: 'Quiet songs')],
      playlists: const [
        (id: 'PLyoutubepageslst', title: 'Walks', podcast: false),
        (id: 'PLyoutubepagespod', title: 'The sitting podcast', podcast: true),
      ],
      shorts: const [(id: 'pagesshort1', title: 'In a minute')],
    );
    await youtube.listing('PLyoutubepagesprv', [{'id': 'pagesprivat', 'title': 'Mine alone', 'private': true}]);
    await backend.account(email: 'pages@example.com', password: 'correct horse', plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final player = ui.services.player;
    Finder row(String text) => find.widgetWithText(EpisodeRow, text).hitTestable();
    Finder tab(String label) => find.descendant(of: find.byType(ChannelTabBar), matching: find.text(label)).hitTestable();
    Finder link(String label) => find.widgetWithText(SleeveLink, label).hitTestable();
    Future<void> share(String url) async {
      await openLink(ui.tester.element(find.byType(Navigator).first), Uri.parse(url));
      await ui.tester.pump();
    }
    Podcast? shown(String url) => library.podcastBySource(url);

    // A shared video opens, and that's all: here by a short link to it.
    await share('${await _shortLink('https://youtu.be/pagesvideo1?list=PLyoutubepageslst')}');
    await ui.until('its page', () => find.byType(PlayPill).hitTestable().evaluate().isNotEmpty);
    expect(find.byType(VideoSleeve), findsOneWidget);
    expect(find.text('What A long sit is about'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing, reason: 'nothing asked');
    expect(library.podcasts, isEmpty, reason: 'nothing added');
    expect(player.current, isNull, reason: 'nothing played');

    // To its channel, whose videos list.
    await ui.click(link(_channel.name));
    await ui.until('its videos', () => row('A long sit').evaluate().isNotEmpty && row('A short walk').evaluate().isNotEmpty);
    await ui.until('its tabs', () => tab('Playlists').evaluate().isNotEmpty);
    expect(tab('Shorts'), findsOneWidget);
    expect(tab('Live'), findsOneWidget);
    expect(tab('Releases'), findsOneWidget);

    // The sheet of a video that's in a list.
    await ui.click(row('A short walk'));
    await ui.until('its sheet', () => find.byType(EpisodeSheet).evaluate().isNotEmpty);
    await ui.press(LogicalKeyboardKey.escape);

    await ui.click(tab('Shorts'));
    await ui.until('its Shorts', () => row('In a minute').evaluate().isNotEmpty);
    expect(row('A long sit'), findsNothing);

    // Live streams open, and don't play.
    await ui.click(tab('Live'));
    await ui.until('its streams', () => row('Sitting now').evaluate().isNotEmpty && row('Sitting soon').evaluate().isNotEmpty);
    expect(find.descendant(of: row('Sitting now'), matching: find.byType(PlayButton)), findsNothing);
    expect(find.descendant(of: row('Sitting now'), matching: find.text('LIVE')), findsOneWidget);
    expect(find.descendant(of: row('Sitting soon'), matching: find.byType(LiveTag)), findsOneWidget);
    await ui.click(row('Sitting now'));
    await ui.until('its sheet', () => find.byType(OpenOnYouTube).evaluate().isNotEmpty);
    await ui.press(LogicalKeyboardKey.escape);

    // Podcasts come first among the playlists.
    await ui.click(tab('Playlists'));
    final playlists = find.byType(ResultRow).hitTestable();
    await ui.until('its playlists', () => playlists.evaluate().length == 2);
    expect([for (final p in ui.tester.widgetList<ResultRow>(playlists)) (p.title, p.subtitle)], [
      ('The sitting podcast', 'Podcast'),
      ('Walks', ''),
    ]);

    // A playlist lists its videos, and leads back to the channel.
    await ui.click(playlists.first);
    await ui.until('its videos', () => row('A long sit').evaluate().isNotEmpty && link(_channel.name).evaluate().isNotEmpty);
    await ui.click(row('A long sit'));
    final sheet = find.byType(EpisodeSheet);
    await ui.until('its sheet', () => sheet.evaluate().isNotEmpty);
    await ui.click(find.descendant(of: sheet, matching: find.text(_channel.name)));
    await ui.until('the channel', () => sheet.evaluate().isEmpty && tab('Videos').evaluate().isNotEmpty);

    // A release leads to its channel: from the channel's page at once, and by
    // its link, which YouTube's page of it doesn't say.
    await ui.click(tab('Releases'));
    await ui.until('its releases', () => playlists.evaluate().length == 1);
    await ui.click(playlists);
    expect(link(_channel.name), findsOneWidget);
    await ui.until('its videos', () => row('A long sit').evaluate().isNotEmpty);
    await share('https://www.youtube.com/playlist?list=PLyoutubepagesep1');
    await ui.until('whose it is', () => find.text('Quieter songs').hitTestable().evaluate().isNotEmpty && link(_channel.name).evaluate().isNotEmpty);
    await ui.click(link(_channel.name));
    await ui.until('the channel', () => tab('Releases').evaluate().isNotEmpty);

    // One place in a video, wherever it is opened.
    final single = library.episodes(shown('https://www.youtube.com/watch?v=pagesvideo1')!.id).single;
    final listed = library.episodes(shown('https://www.youtube.com/playlist?list=PLyoutubepagespod')!.id).firstWhere((e) => e.title == 'A long sit');
    expect(listed.id, isNot(single.id));
    library.savePosition(listed.id, const Duration(minutes: 4));
    expect(library.episode(single.id)!.position, const Duration(minutes: 4));
    library.setPlayed([single.id], true);
    expect(library.episode(listed.id)!.played, isTrue);

    // A live video's own page, and its channel by a link to a tab.
    await share('https://www.youtube.com/live/pageslive01');
    await ui.until('its page', () => find.byType(OpenOnYouTube).hitTestable().evaluate().isNotEmpty);
    expect(find.byType(LiveTag).hitTestable(), findsOneWidget);
    expect(find.byType(PlayPill).hitTestable(), findsNothing);
    await share('https://www.youtube.com/@quietrooms/podcasts');
    await ui.until('its playlists', () => playlists.evaluate().length == 2);

    // One that YouTube tells nothing of says why.
    await share('https://www.youtube.com/watch?v=pagesprivat');
    await ui.until('why', () => find.text('YouTube says: Private video').hitTestable().evaluate().isNotEmpty);

    // Search opens a video too, and its play button plays it.
    await ui.youtube.search('youtube pages', const [(id: 'pagesvideo2', title: 'A short walk', channel: 'Quiet Rooms', length: '10:00')]);
    await ui.sidebar(Section.search.label);
    final field = find.byType(TextField).hitTestable();
    await ui.tester.enterText(field, 'youtube pages');
    await ui.click(find.widgetWithText(TextButton, 'YouTube').hitTestable());
    final result = find.widgetWithText(ResultRow, 'A short walk').hitTestable();
    await ui.until('the video', () => result.evaluate().isNotEmpty);
    await ui.click(result);
    await ui.until('its page', () => find.byType(PlayPill).hitTestable().evaluate().isNotEmpty);
    expect(player.current, isNull);
    expect(link(_channel.name), findsOneWidget);

    // Followed, a channel brings its videos, without its Shorts and what's
    // still live, and keeps its tabs.
    await ui.settings(SettingsPane.account);
    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, 'pages@example.com');
    await ui.tester.enterText(form.last, 'correct horse');
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);
    await ui.sidebar(Section.library.label);
    appNavigation.openShow(shown('https://www.youtube.com/channel/${_channel.id}')!.id);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the channel', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    await ui.until('its episodes', () => library.podcasts.any((p) => p.kind == PodcastKind.youtubeFeed && p.refreshedAt != null));
    final channel = library.podcasts.single;
    expect({for (final e in library.episodes(channel.id)) e.title}, {'A long sit', 'A short walk'});
    expect(library.episodes(channel.id).firstWhere((e) => e.title == 'A long sit').played, isTrue, reason: 'played elsewhere');
    await ui.until('its tabs', () => tab('Playlists').evaluate().isNotEmpty);

    // The stream ends: now it's an episode.
    await const YouTube().listing('UU$_rest', [_video('pageslive01', 'Sitting now'), _video('pagesvideo1', 'A long sit'), _video('pagesvideo2', 'A short walk')]);
    await ui.services.podcasts.refresh(channel);
    expect({for (final e in library.episodes(channel.id)) e.title}, {'Sitting now', 'A long sit', 'A short walk'});
    expect(library.latest().map((e) => e.title), contains('Sitting now'));
  },
);
