// A video YouTube lists with no title, private, deleted or not out yet, is
// none of a playlist's episodes until it has one, and then a new one; a video
// renamed on YouTube is renamed here, but a listing's title gives way to the
// one the video's own page says.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/ui.dart' show EpisodeRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'untitled@example.com';
const _password = 'correct horse';
const _playlist = 'PLuntitledvideosaa';
const _url = 'https://www.youtube.com/playlist?list=$_playlist';
/// Another playlist of [_out]'s, whose listing gives its page another title.
const _known = 'PLuntitledvideoskn';
const _out = 'auntitled01';
const _coming = 'auntitled02';

Map<String, Object?> _video(String id, String? title) =>
  {'id': id, 'lockup': true, 'duration_seconds': 600, if (title == null) 'missing_title': true else 'title': title};

void main() => uiTest(
  'a video with no title waits until it has one, and a renamed one is renamed',
  before: (backend) async {
    await const YouTube().listing(_playlist, [_video(_coming, null), _video(_out, 'Out now')], title: 'Untitled for now');
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;
    Finder row(String text) => find.widgetWithText(EpisodeRow, text).hitTestable();

    // Looked at, the playlist lists the one that's out.
    appNavigation.openYouTube(parseYouTubeLink(_url)!);
    await ui.until('its video', () => row('Out now').evaluate().isNotEmpty);
    expect(find.byType(EpisodeRow).hitTestable(), findsOneWidget);
    expect(find.textContaining(_coming), findsNothing);

    await ui.settings(SettingsPane.account);
    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, _email);
    await ui.tester.enterText(form.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => podcasts.paid() ?? false);

    // Followed, it has that one alone.
    final show = await podcasts.followYouTube(parseYouTubeLink(_url)!, CancellationToken());
    await ui.until('its episodes', () => library.podcast(show.id)?.refreshedAt != null);
    expect([for (final e in library.episodes(show.id)) e.title], ['Out now']);

    // The other comes out, a new episode, and the first is renamed.
    await const YouTube().listing(_playlist, [_video(_coming, 'Out at last'), _video(_out, 'Renamed')], title: 'Untitled for now');
    await podcasts.refresh(library.podcast(show.id)!);
    expect({for (final e in library.episodes(show.id)) e.title}, {'Out at last', 'Renamed'});
    expect(library.latest().first.title, 'Out at last', reason: 'new when it came out');

    await ui.sidebar(Section.library.label);
    appNavigation.openShow(show.id);
    await ui.until('both', () => row('Out at last').evaluate().isNotEmpty && row('Renamed').evaluate().isNotEmpty);
    expect(find.textContaining('YouTube video'), findsNothing);

    // The playlist gives this viewer one of the titles YouTube is testing; the
    // video's own page gives the one it's known by, which then stays.
    await const YouTube().listing(_known, [_video(_out, 'Known by')]);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/watch?v=$_out')!);
    await ui.until('its page’s title', () => library.episodes(show.id).any((e) => e.title == 'Known by'));
    await podcasts.refresh(library.podcast(show.id)!);
    expect({for (final e in library.episodes(show.id)) e.title}, {'Out at last', 'Known by'});
  },
);
