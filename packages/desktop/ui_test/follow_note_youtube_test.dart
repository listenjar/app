// Following a YouTube playlist offers to notify of its new videos, from its
// own page and over Now Playing. With an RSS feed too, the note leads to its
// link instead, and keeping a single video, which never gets new ones, offers
// nothing.
import 'package:desktop/library.dart' show Podcast;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/now_playing.dart' show NowPlaying;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/sign_in.dart';

const _email = 'follow-note@example.com';
const _password = 'correct horse';
const _plain = 'PLfollownoteplain1';
const _withRss = 'PLfollownotewrss01';
const _watched = 'PLfollownotewatch1';

void main() => uiTest(
  'Following a YouTube playlist offers to notify of its new videos',
  before: (backend) async {
    await const YouTube().listing(_plain, title: 'Quiet videos', const [{'id': 'afollownt01', 'title': 'Two seconds'}]);
    await const YouTube().listing(_withRss, title: 'Quiet audio', const [{'id': 'afollownt02', 'title': 'Two seconds more'}]);
    await const YouTube().listing(_watched, title: 'Quiet nights', const [{'id': 'afollownt03', 'title': 'Two seconds again'}]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000);
  },
  (ui) async {
    final (library, player) = (ui.services.library, ui.services.player);
    final system = Notifier(ui)..saysYes = true;
    await ui.signIn(_email, _password);
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    final note = find.byType(SnackBar);
    final notify = find.widgetWithText(TextButton, 'Notify me').hitTestable();
    Finder said(String words) => find.descendant(of: note, matching: find.text(words));
    Podcast show(String title) => library.podcasts.singleWhere((p) => p.title == title);
    final add = find.byTooltip('Follow').hitTestable();

    /// Opens [playlist], and waits for YouTube to say it's called [title].
    Future<void> open(String playlist, String title) async {
      appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$playlist')!);
      await ui.until('the playlist', () => add.evaluate().isNotEmpty && find.text(title).hitTestable().evaluate().isNotEmpty);
    }

    /// Takes up what the note offers, once it has come up.
    Future<void> takeUp() async {
      await ui.until('the offer', () => notify.evaluate().isNotEmpty);
      await ui.click(notify);
    }

    Future<void> choose(String way) async {
      await ui.click(add);
      final entry = find.widgetWithText(MenuItemButton, way);
      await ui.until('the choices', () => entry.evaluate().isNotEmpty);
      await ui.click(entry);
    }

    await open(_plain, 'Quiet videos');
    await choose('Follow');
    await ui.until('the note', () => said('Following “Quiet videos”.').evaluate().isNotEmpty);
    await takeUp();
    await ui.until('that it will', () => said('We’ll tell you when “Quiet videos” has\u00A0a\u00A0new\u00A0episode.').evaluate().isNotEmpty);
    expect((show('Quiet videos').notify, system.access), (true, 'on'));

    // With its RSS feed, the note is about that.
    await open(_withRss, 'Quiet audio');
    await choose('Follow with RSS feed');
    await ui.until('the note', () => said('Following “Quiet audio”, with its RSS feed. Tap RSS for the link.').evaluate().isNotEmpty);
    expect(find.text('Notify me'), findsNothing);
    expect(show('Quiet audio').notify, isFalse);

    // From Now Playing's Save video, the note is over Now Playing.
    await open(_watched, 'Quiet nights');
    final watched = library.podcastBySource('https://www.youtube.com/playlist?list=$_watched')!;
    await ui.until('its video', () => library.episodes(watched.id).isNotEmpty);
    await player.playEpisode(library.episodes(watched.id).single);
    appNavigation.openNowPlaying();
    await ui.until('Now Playing', () => find.byType(NowPlaying).hitTestable().evaluate().isNotEmpty);
    await ui.click(find.descendant(of: find.byType(NowPlaying), matching: find.byTooltip('More')).hitTestable().first);
    final save = find.widgetWithText(MenuItemButton, 'Add to Library or podcast…');
    await ui.until('its menu', () => save.evaluate().isNotEmpty);
    await ui.click(save);
    await ui.click(find.text('Follow “Quiet nights”').hitTestable());
    final over = find.descendant(of: find.byType(NowPlaying), matching: notify);
    await ui.until('the offer', () => over.evaluate().isNotEmpty);
    await ui.click(over);
    await ui.until('it on', () => show('Quiet nights').notify);
  },
);
