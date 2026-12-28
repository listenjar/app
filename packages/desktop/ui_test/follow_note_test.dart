// Following a podcast by hand says so in a note that offers to notify of its
// new episodes, on a phone and on a computer, clear of the mini player and
// the tabs. Taking it up turns on the switch the show's own menu has, asking
// the system the first time. It goes by itself, and offers nothing for a show
// that notifies already or can't, nor says a word of what an import brings.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/follow_note.dart' show tellFollowed;
import 'package:desktop/library.dart' show Podcast;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/now_playing.dart' show MiniPlayer;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/ui.dart' show EpisodeSheet;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _client = 'follow-note';
const _phone = Size(390, 844);

/// As long as podcasts name themselves.
const _long = 'The Long and Winding Road Home: Conversations on Science, History and Everything Else Worth Staying Up For';

void main() => uiTest(
  'Following a podcast offers to notify of its new episodes',
  size: _phone,
  counted: (client: _client, asks: false),
  (ui) async {
    final (library, podcasts, player) = (ui.services.library, ui.services.podcasts, ui.services.player);
    final tester = ui.tester;
    final system = Notifier(ui);

    final note = find.byType(SnackBar);
    final offer = find.widgetWithText(TextButton, 'Notify me');
    final notify = offer.hitTestable();
    Finder said(String words) => find.descendant(of: note, matching: find.text(words));
    Podcast show(String title) => library.podcasts.singleWhere((p) => p.title == title);
    Future<void> tab(Section section) => ui.click(find.descendant(of: find.byType(NavigationBar), matching: find.text(section.label)));

    /// Searches the podcasts for [query], or what's at a link.
    Future<void> search(String query) async {
      appNavigation.openSearch(youtube: false);
      await tester.pump();
      await tester.enterText(find.byType(TextField).hitTestable(), query);
      await tester.pump();
    }

    /// Follows the show titled [title] from its row in Search.
    Future<void> followFound(String title) async {
      await search(ui.podcast.search(title));
      final follow = find.byTooltip('Follow').hitTestable();
      await ui.until('$title found', () => find.text(title).hitTestable().evaluate().isNotEmpty && follow.evaluate().isNotEmpty);
      await ui.click(follow);
      await ui.until('the note', () => said('Following “$title”.').evaluate().isNotEmpty);
    }

    /// Follows what's at [link], typed into Search.
    Future<void> followLink(String link) async {
      await search(link);
      final follow = find.widgetWithText(TextButton, 'Follow').hitTestable();
      await ui.until('the link', () => follow.evaluate().isNotEmpty);
      await ui.click(follow);
    }

    /// Takes up what the note offers, once it has come up.
    Future<void> takeUp() async {
      await ui.until('the offer', () => notify.evaluate().isNotEmpty);
      await ui.click(notify);
    }

    /// Where the note's card is, once it has arrived.
    Future<Rect> card() async {
      final material = find.descendant(of: note, matching: find.byType(Material)).first;
      var before = Rect.zero;
      await ui.until('the note to be still', () {
        final now = tester.getRect(material);
        final still = now == before && !now.isEmpty;
        before = now;
        return still;
      });
      return before;
    }

    // An import brings many, and says nothing of any.
    await podcasts.importOpml('''
<opml version="2.0"><body>
  <outline type="rss" text="Brought one" xmlUrl="${'${ui.podcast.feedOf('Brought one')}'.replaceAll('&', '&amp;')}"/>
  <outline type="rss" text="Brought two" xmlUrl="${'${ui.podcast.feedOf('Brought two')}'.replaceAll('&', '&amp;')}"/>
</body></opml>''');
    await ui.until('both', () => library.podcasts.length == 2);
    await tester.pump();
    expect(note, findsNothing);

    // Found in Search, followed: the note floats above the tabs, its button big
    // enough to press. Nothing is on, nor asked of the system, till they do.
    await tab(Section.search);
    await followFound('Left alone');
    expect(offer, findsOneWidget);
    var at = await card();
    final tabs = tester.getRect(find.byType(NavigationBar));
    expect(at.bottom, lessThanOrEqualTo(tabs.top - 8));
    expect((at.left, at.right), (12, _phone.width - 12));
    expect(tester.getSize(notify).height, greaterThanOrEqualTo(44));
    expect(show('Left alone').notify, isFalse);
    expect(system.asked, isEmpty);

    // Left alone, it goes by itself.
    await ui.until('it gone', () => note.evaluate().isEmpty);
    expect(show('Left alone').notify, isFalse);
    expect(system.asked, isEmpty);

    // The system asks, they say no: as from the show's menu.
    await followFound('Told no');
    await takeUp();
    await ui.until('what the system said', () => said('Notifications are off for Listenjar.').evaluate().isNotEmpty);
    expect(show('Told no').notify, isFalse);
    expect(system.asked, contains('ask'));
    await ui.click(find.text('Open settings'));
    expect(system.asked, contains('settings'));

    // They allow it there. With something playing, the note is above the mini
    // player.
    system.access = 'on';
    await player.playEpisode(library.episodes(show('Left alone').id).single);
    await ui.until('the mini player', () => find.descendant(of: find.byType(MiniPlayer), matching: find.text('Left alone')).hitTestable().evaluate().isNotEmpty);
    await followFound('Told yes');
    at = await card();
    final mini = tester.getRect(find.byType(MiniPlayer));
    expect(at.bottom, lessThanOrEqualTo(mini.top - 8));
    await takeUp();
    await ui.until('that it will', () => said('We’ll tell you when “Told yes” has\u00A0a\u00A0new\u00A0episode.').evaluate().isNotEmpty);
    expect(offer, findsNothing);
    expect((show('Told yes').notify, show('Told no').notify), (true, false));
    expect((await card()).bottom, lessThanOrEqualTo(mini.top - 8));
    await ui.until('it gone', () => note.evaluate().isEmpty);

    // On already: only that it's followed.
    await followLink('${ui.podcast.feedOf('Told yes')}');
    await ui.until('the note', () => said('Following “Told yes”.').evaluate().isNotEmpty);
    expect(offer, findsNothing);

    // A link to an RSS feed, and one to Apple Podcasts, which opens the show.
    await followLink('${ui.podcast.feedOf('By its feed')}');
    await ui.until('the note', () => said('Following “By its feed”.').evaluate().isNotEmpty);
    expect(offer, findsOneWidget);
    await followLink(await ui.podcast.appleLink('From Apple'));
    await ui.until('the note', () => said('Following “From Apple”.').evaluate().isNotEmpty);
    expect(offer, findsOneWidget);
    await takeUp();
    await ui.until('that it will', () => said('We’ll tell you when “From Apple” has\u00A0a\u00A0new\u00A0episode.').evaluate().isNotEmpty);
    expect(show('From Apple').notify, isTrue);

    // To an episode there: the offer waits for it to close.
    await followLink(await ui.podcast.appleLink('An episode of', episode: true));
    await ui.until('the episode', () => find.byType(EpisodeSheet).evaluate().isNotEmpty);
    expect(offer, findsNothing);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the note', () => said('Following “An episode of”.').evaluate().isNotEmpty);
    expect(offer, findsOneWidget);

    // To one that isn't there, which it says first.
    await followLink(await ui.podcast.appleLink('No episode of', gone: true));
    await ui.until('what happened', () => said('Couldn’t find that episode in “No episode of”.').evaluate().isNotEmpty);
    await ui.until('the note', () => said('Following “No episode of”.').evaluate().isNotEmpty);
    expect(offer, findsOneWidget);

    // From the show's own page.
    final looked = await podcasts.open(ui.podcast.feedOf('Looked at'), CancellationToken());
    appNavigation.openShow(looked.id);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the show', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    await ui.until('the note', () => said('Following “Looked at”.').evaluate().isNotEmpty);
    expect(offer, findsOneWidget);

    // Unfollowed before they take it up: nothing to turn on.
    await podcasts.unfollow(show('Looked at'));
    await takeUp();
    await ui.until('it gone', () => note.evaluate().isEmpty);
    expect(library.podcasts.where((p) => p.title == 'Looked at'), isEmpty);

    // A YouTube show whose new videos stopped with the plan can't notify.
    final paused = podcasts.openYouTubeNow(parseYouTubeLink('https://www.youtube.com/playlist?list=PLfollownoteaaaaaa')!, title: 'Stopped')!;
    library.follow(paused.id);
    tellFollowed(tester.element(find.byType(Navigator).first), paused);
    await ui.until('the note', () => said('Following “Stopped”.').evaluate().isNotEmpty);
    expect(offer, findsNothing);

    // A long name on a small phone with large text: all of it is there, over
    // its button, which is as wide as the note.
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await ui.window(const Size(320, 640));
    final long = await podcasts.open(ui.podcast.feedOf(_long), CancellationToken(), follow: true);
    tellFollowed(tester.element(find.byType(Navigator).first), long);
    await ui.until('the note', () => said('Following “$_long”.').evaluate().isNotEmpty);
    at = await card();
    expect(at.top, greaterThanOrEqualTo(0));
    expect(at.bottom, lessThanOrEqualTo(tester.getRect(find.byType(MiniPlayer)).top - 8));
    expect(tester.getRect(notify).top, greaterThan(tester.getRect(said('Following “$_long”.')).bottom));
    tester.platformDispatcher.clearTextScaleFactorTestValue();

    // On a computer it's in the middle of the page, above its mini player, and
    // moves with the window.
    for (final window in const [Size(1200, 800), Size(800, 700)]) {
      await ui.window(window);
      at = await card();
      final mini = tester.getRect(find.byType(MiniPlayer));
      expect(at.bottom, lessThanOrEqualTo(mini.top - 8), reason: '$window');
      expect(at.center.dx, closeTo(mini.center.dx, 1), reason: '$window');
      expect(at.width, lessThanOrEqualTo(480), reason: '$window');
    }
    await takeUp();
    await ui.until('it on', () => show(_long).notify);

    // Counted each time one was turned on from a note, and never which.
    const name = 'notifications_turned_on';
    final counted = await ui.heard('it counted', () => told(_client), (t) => t.events.where((e) => e.name == name).length == 3);
    expect({for (final e in counted.events) if (e.name == name) '${e.properties}'}, {'{from: follow}'});
  },
);
