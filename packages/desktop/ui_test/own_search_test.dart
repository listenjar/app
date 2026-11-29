// A podcast of the listener's own searches all of YouTube from the top of
// its page, and takes what they add.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show PodcastKind;
import 'package:desktop/shell.dart' show Section;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

void main() => uiTest(
  'a podcast of the listener’s own is filled from YouTube’s search at its top',
  before: (backend) => backend.account(email: 'own-search@example.com', password: 'correct horse', plan: Plan.paid),
  (ui) async {
    final library = ui.services.library;
    const silence = (id: 'aaaaaaaaaaa', title: 'On silence', channel: 'Quiet Talks', length: '1:02:03');
    const noise = (id: 'bbbbbbbbbbb', title: 'On noise', channel: 'Loud Talks', length: '4:05');
    const rest = (id: 'ccccccccccc', title: 'On rest', channel: 'Quiet Talks', length: '6:07');
    // One Listenjar hosts, whose feed isn't here signed out.
    final hosted = await ui.services.podcasts.follow(ui.podcast.feed, CancellationToken());
    library.setCloudFeed(hosted.id, 'feed-1');
    final talks = library.createOwn('Talks');
    await ui.until('its row', () => find.text('Talks').evaluate().isNotEmpty);

    final field = find.ancestor(
      of: find.text('Search YouTube or paste a link to add videos'),
      matching: find.byType(TextField),
    ).hitTestable();
    final open = find.byType(TextField).hitTestable();
    final add = find.widgetWithText(TextButton, 'Add');

    /// Searches for [query], which finds [first], not found before, and noise.
    Future<void> search(String query, ({String id, String title, String channel, String length}) first) async {
      await ui.youtube.search(query, [first, noise]);
      await ui.tester.enterText(open.last, query);
      await ui.until('the results', () => find.text(first.title).evaluate().isNotEmpty && add.evaluate().length == 2);
    }

    await ui.sidebar(Podcasts.show);
    await ui.until('the field', () => field.evaluate().length == 1);
    await ui.click(field);
    await search('quiet', silence);
    await ui.click(add.first);
    expect(find.text('Sign in to add to “${Podcasts.show}”'), findsOneWidget);
    await ui.click(find.text('Not now'));
    await ui.press(LogicalKeyboardKey.escape);
    library.setCloudFeed(hosted.id, null);
    await ui.until('no field', () => field.evaluate().isEmpty);

    // Signed out, searching is free; adding asks to sign in.
    await ui.sidebar('Talks');
    await ui.until('the field', () => field.evaluate().length == 1);
    await ui.click(field);
    await search('talks', rest);
    await ui.click(add.first);
    expect(find.widgetWithText(TextButton, 'Sign in'), findsOneWidget);
    expect(library.episodes(talks.id), isEmpty);
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, 'own-search@example.com');
    await ui.tester.enterText(form.last, 'correct horse');
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the account', () => ui.services.account.user != null);

    await ui.sidebar('Talks');
    await ui.until('the field', () => field.evaluate().length == 1);
    await ui.click(field);
    final typed = ui.tester.state(find.descendant(of: open.last, matching: find.byType(EditableText)));
    await search('more talks', silence);
    expect(typed.mounted, isTrue, reason: 'the results leave the field as it is, caret and all');
    expect(find.text('Add to “Talks”'), findsOneWidget);
    await ui.click(add.first);
    await ui.until('the video added', () => find.text('Added').evaluate().length == 1);
    expect(add, findsOneWidget, reason: 'the results stay, to add more');
    final episode = library.episodes(talks.id).single;
    expect(episode.title, 'On silence');
    expect(episode.duration, const Duration(hours: 1, minutes: 2, seconds: 3));

    // Typed in, so space types and the player hears nothing.
    await ui.press(LogicalKeyboardKey.space);
    expect(ui.services.player.playing, isFalse);

    await ui.click(find.widgetWithText(TextButton, 'Done'));
    expect(find.text('On noise'), findsNothing);
    expect(find.text('On silence').hitTestable(), findsOneWidget, reason: 'its page, with the episode');

    // What it has already says so; a search that fails can be tried again.
    await ui.click(field);
    await ui.youtube.search('broken', null);
    await ui.tester.enterText(open.last, 'broken');
    await ui.until('the failure', () => find.text('Couldn’t search YouTube.').evaluate().isNotEmpty);
    await ui.youtube.search('broken', [silence, noise]);
    await ui.click(find.widgetWithText(TextButton, 'Try again'));
    await ui.until('the results', () => find.text('Added').evaluate().length == 1 && add.evaluate().length == 1);

    // Escape leaves, as Done does.
    await ui.tester.tap(open.last);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('its page', () => find.text('Add to “Talks”').evaluate().isEmpty);
    expect(library.podcasts.where((p) => p.kind == PodcastKind.youtube), isEmpty, reason: 'nothing played, nothing kept');
    await ui.sidebar(Section.library.label);
  },
);
