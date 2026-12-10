// Listen Now is the library's: nothing played once from search, nor a show
// only looked at, is there. A video is, where it was left, once it goes to a
// podcast of the listener's own.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/home_page.dart' show HomePage;
import 'package:desktop/library.dart' show PodcastEpisode;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'listen-now@example.com';
const _password = 'correct horse';
const _video = (id: 'alistennow1', title: 'Looked up once');

void main() => uiTest(
  'Listen Now has what is in the library, and nothing only looked at or played once',
  before: (backend) async {
    await const YouTube().playlist('PLlistennowaaaaaa', const [_video]);
    // Nothing of Listenjar Cloud's: what they make stays on this device.
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final (library, player, podcasts) = (ui.services.library, ui.services.player, ui.services.podcasts);
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the account', () => ui.services.account.user != null);

    Finder onListenNow(String text) => find.descendant(of: find.byType(HomePage), matching: find.textContaining(text));

    /// Plays [episode] and leaves it there.
    Future<void> leaveAt(PodcastEpisode episode, Duration place) async {
      await player.playEpisode(episode);
      await ui.until('it playing', () => player.current?.id == episode.id && player.playing && !player.loading);
      await player.seek(place);
      await player.stop();
    }

    final own = library.createOwn('Talks');
    final followed = await podcasts.follow(ui.podcast.feed, CancellationToken());
    final looked = await podcasts.open(ui.podcast.feedOf('Looked at'), CancellationToken());
    await ui.sidebar(Section.home.label);
    await ui.until('what’s new', () => onListenNow(Podcasts.show).evaluate().isNotEmpty);
    expect(onListenNow('Looked at'), findsNothing, reason: 'nothing of it is news to them');

    await leaveAt(library.episodes(followed.id).single, const Duration(minutes: 1));
    await leaveAt(library.episodes(looked.id).single, const Duration(minutes: 2));

    final play = find.byTooltip('Play').hitTestable();
    await ui.sidebar(Section.search.label);
    await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=${_video.id}');
    await ui.until('the video', () => play.evaluate().isNotEmpty);
    await ui.click(play);
    await ui.until('the video playing', () => player.current?.youtubeId == _video.id && player.playing && !player.loading);
    await player.seek(const Duration(minutes: 3));
    final video = player.current!;
    await player.stop();

    await ui.sidebar(Section.home.label);
    await ui.until('where they left off', () => find.text('Continue listening').evaluate().isNotEmpty);
    expect(library.inProgress().map((e) => e.podcastTitle), [Podcasts.show]);
    expect(onListenNow(Podcasts.show), findsOneWidget);
    expect(onListenNow('Looked at'), findsNothing);
    expect(onListenNow(_video.title), findsNothing);

    // Played on, and added while it plays.
    await player.playEpisode(library.youtubeVideo(_video.id)!);
    await ui.until('the video playing', () => player.playing && !player.loading);
    expect(player.position, const Duration(minutes: 3));
    await ui.sidebar(Section.search.label);
    final found = find.byType(ResultRow).hitTestable();
    await ui.until('the video', () => found.evaluate().isNotEmpty);
    await ui.hold(found.first);
    await ui.click(find.widgetWithText(MenuItemButton, own.title));
    await ui.until('it added', () => library.episodes(own.id).isNotEmpty);
    expect(player.playing, isTrue, reason: 'it plays on');
    expect((player.current?.id, player.current?.podcastTitle), (video.id, own.title));
    expect(player.mediaItem.value?.album, own.title);
    await player.seek(const Duration(minutes: 4));
    await player.stop();

    await ui.sidebar(Section.home.label);
    await ui.until('the video', () => onListenNow(_video.title).evaluate().isNotEmpty);
    expect(library.inProgress().map((e) => (e.podcastTitle, e.position)), [
      (own.title, const Duration(minutes: 4)),
      (Podcasts.show, const Duration(minutes: 1)),
    ]);
    expect(library.episodes(own.id), hasLength(1));
    expect(onListenNow('Looked at'), findsNothing);
  },
);
