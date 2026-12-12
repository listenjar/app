// When a YouTube video came out, everywhere it lists: how long ago on a
// playlist or channel (including already-followed channels backfilled across
// pages and new videos on refresh), and the day once Search looks up its link,
// its page or sheet opens, or it plays.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sleeve.dart' show PlayPill;
import 'package:desktop/ui.dart' show EpisodeRow, EpisodeSheet;
import 'package:desktop/video_page.dart' show VideoSleeve;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'listed-dates@example.com';
const _password = 'correct horse';
const _playlist = 'PLlisteddatesaaa';
const _recent = (id: 'adated00001', title: 'This week');
const _old = (id: 'adated00002', title: 'Years back');

const _channel = (id: 'UClisteddatesaaaaaaaaaaa', name: 'Dated Channel');
final _rest = _channel.id.substring(2);
const _chFirst = (id: 'adated00003', title: 'Channel first page');
const _chSecond = (id: 'adated00004', title: 'Channel second page');
const _chNew = (id: 'adated00005', title: 'Arrived while away');

void main() => uiTest(
  'YouTube videos show their dates across playlists, channels, playback, sheets and pasted links',
  before: (backend) async {
    final threeDaysAgo = DateTime.now().toUtc().subtract(const Duration(days: 3, hours: 2)).toIso8601String();
    const youtube = YouTube();
    await youtube.listing(_playlist, [
      {'id': _recent.id, 'title': _recent.title, 'published_at': threeDaysAgo, 'lockup': true, 'duration_seconds': 600},
      {'id': _old.id, 'title': _old.title, 'published_at': '2019-03-05T12:30:00Z', 'lockup': true, 'duration_seconds': 600},
    ]);
    await youtube.channel(_channel.id, handle: 'datedchannel', name: _channel.name, tabs: ['featured', 'videos']);
    await youtube.listing(
      'UU$_rest',
      [
        {'id': _chFirst.id, 'title': _chFirst.title, 'published_at': threeDaysAgo, 'lockup': true, 'duration_seconds': 600},
      ],
      more: [
        [
          {'id': _chSecond.id, 'title': _chSecond.title, 'published_at': '2020-04-06T12:30:00Z', 'lockup': true, 'duration_seconds': 600},
        ],
      ],
    );
    await youtube.listing('UULF$_rest', [
      {'id': _chFirst.id, 'title': _chFirst.title, 'published_at': threeDaysAgo, 'lockup': true, 'duration_seconds': 600},
      {'id': _chSecond.id, 'title': _chSecond.title, 'published_at': '2020-04-06T12:30:00Z', 'lockup': true, 'duration_seconds': 600},
    ]);
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;
    final player = ui.services.player;
    Finder row(String title) => find.widgetWithText(EpisodeRow, title).hitTestable();
    Finder says(String title, String text) => find.descendant(of: row(title), matching: find.textContaining(text));

    // A pasted video link in Search shows its exact day before it's in the library.
    await ui.sidebar(Section.search.label);
    final field = find.byType(TextField).hitTestable();
    await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=${_chSecond.id}');
    final result = find.widgetWithText(ResultRow, _chSecond.title).hitTestable();
    await ui.until('the pasted video', () => result.evaluate().isNotEmpty);
    expect(find.descendant(of: result, matching: find.textContaining('Apr 6, 2020')), findsOneWidget);

    // An unfollowed playlist says how long ago each video came out.
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    await ui.until('its videos', () => says(_recent.title, ' ago').evaluate().isNotEmpty && says(_old.title, ' ago').evaluate().isNotEmpty);
    expect(says(_recent.title, '3 days ago'), findsOneWidget);
    expect(says(_old.title, ' years ago'), findsOneWidget);

    // Its own page gives the day, and the playlist says it from then on.
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/watch?v=${_old.id}')!);
    await ui.until('its page', () => find.byType(VideoSleeve).evaluate().isNotEmpty && find.byType(PlayPill).hitTestable().evaluate().isNotEmpty);
    await ui.click(find.byTooltip('Back').hitTestable().first);
    await ui.until('its day', () => says(_old.title, 'Mar 5, 2019').evaluate().isNotEmpty);
    expect(says(_old.title, ' ago'), findsNothing);
    expect(says(_recent.title, '3 days ago'), findsOneWidget, reason: 'one video’s page says nothing of another');

    // Sign in and follow a two-page channel.
    await ui.settings(SettingsPane.account);
    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, _email);
    await ui.tester.enterText(form.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => podcasts.paid() ?? false);

    final show = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/channel/${_channel.id}')!, CancellationToken());
    await ui.until('its episodes', () => library.podcast(show.id)?.refreshedAt != null);
    expect(library.youtubeDated(show.id), isTrue);

    // Simulate a channel followed before rough dates existed: neither page's
    // video has a date, and the show hasn't been scanned whole for dates yet.
    library.database
      ..execute('update episodes set published_at = null, published_within = null where podcast_id is ?', [show.id])
      ..execute('update podcasts set dated = 0 where id is ?', [show.id]);
    library.reload();

    await ui.sidebar(Section.library.label);
    appNavigation.openShow(show.id);
    await ui.until('undated rows', () => row(_chFirst.title).evaluate().isNotEmpty && row(_chSecond.title).evaluate().isNotEmpty);
    expect(says(_chFirst.title, ' ago'), findsNothing);
    expect(says(_chSecond.title, ' ago'), findsNothing);

    // Refreshing backfills dates across both pages and marks the show dated.
    await podcasts.refresh(library.podcast(show.id)!);
    await ui.until('backfilled dates', () => says(_chFirst.title, '3 days ago').evaluate().isNotEmpty && says(_chSecond.title, ' years ago').evaluate().isNotEmpty);
    expect(library.youtubeDated(show.id), isTrue);

    // A video arriving on a later refresh keeps its listed age rather than
    // claiming Today.
    final fiveDaysAgo = DateTime.now().toUtc().subtract(const Duration(days: 5, hours: 2)).toIso8601String();
    final threeDaysAgo = DateTime.now().toUtc().subtract(const Duration(days: 3, hours: 2)).toIso8601String();
    await const YouTube().listing(
      'UU$_rest',
      [
        {'id': _chNew.id, 'title': _chNew.title, 'published_at': fiveDaysAgo, 'lockup': true, 'duration_seconds': 600},
        {'id': _chFirst.id, 'title': _chFirst.title, 'published_at': threeDaysAgo, 'lockup': true, 'duration_seconds': 600},
      ],
      more: [
        [
          {'id': _chSecond.id, 'title': _chSecond.title, 'published_at': '2020-04-06T12:30:00Z', 'lockup': true, 'duration_seconds': 600},
        ],
      ],
    );
    await podcasts.refresh(library.podcast(show.id)!);
    await ui.until('the new video’s age', () => says(_chNew.title, '5 days ago').evaluate().isNotEmpty);
    expect(says(_chNew.title, 'Today'), findsNothing);

    // Playing an undated video upgrades it to its exact day even when chapters
    // and notes were already kept.
    final second = library.episodes(show.id).firstWhere((e) => e.youtubeId == _chSecond.id);
    library.keepYouTubeChapters(_chSecond.id, const []);
    library.database.execute(
      "update episodes set description = 'Already kept', published_at = null, published_within = null where id is ?",
      [second.id],
    );
    library.reload();
    await ui.until('undated again', () => says(_chSecond.title, '2020').evaluate().isEmpty && says(_chSecond.title, ' ago').evaluate().isEmpty);
    await player.playEpisode(library.episode(second.id)!);
    await ui.until('it playing', () => !player.loading && (player.playing || player.problem != null));
    expect(player.problem, isNull);
    await ui.until('exact date stored from playback', () {
      final e = library.episode(second.id);
      return e?.publishedAt != null && e?.publishedWithin == null;
    });
    await player.stop();
    await ui.until('exact date from playback', () => says(_chSecond.title, 'Apr 6, 2020').evaluate().isNotEmpty);

    // Opening a video's sheet upgrades its rough date to the exact day too.
    await ui.click(row(_chFirst.title));
    await ui.until('its sheet', () => find.byType(EpisodeSheet).evaluate().isNotEmpty);
    await ui.until('sheet upgrades date', () => library.episodes(show.id).firstWhere((e) => e.youtubeId == _chFirst.id).publishedWithin == null);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('exact day on row', () => says(_chFirst.title, ' ago').evaluate().isEmpty);
  },
);
