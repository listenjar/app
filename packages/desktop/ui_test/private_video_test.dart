// A playlist with a private or deleted video in it, which YouTube lists by a
// placeholder with no label, length or owner, follows and refreshes: the
// placeholder isn't a listing the app can't read.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/ui.dart' show EpisodeRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'private@example.com';
const _password = 'correct horse';
const _playlist = 'PLprivatevideoaaa';
const _url = 'https://www.youtube.com/playlist?list=$_playlist';

const _videos = <Map<String, Object?>>[
  {'id': 'private0003', 'title': 'After it', 'duration_seconds': 600},
  {'id': 'private0002', 'unavailable': true},
  {'id': 'private0001', 'title': 'Before it', 'duration_seconds': 600},
];

void main() => uiTest(
  'a playlist with a private video in it follows and refreshes',
  before: (backend) async {
    await const YouTube().listing(_playlist, _videos, title: 'With a private one');
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;

    await ui.settings(SettingsPane.account);
    final form = find.byType(TextField).hitTestable();
    await ui.until('the form', () => form.evaluate().length == 2);
    await ui.tester.enterText(form.first, _email);
    await ui.tester.enterText(form.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => podcasts.paid() ?? false);

    final show = await podcasts.followYouTube(parseYouTubeLink(_url)!, CancellationToken());
    await ui.until('its episodes', () => library.podcast(show.id)?.refreshedAt != null || library.podcast(show.id)?.refreshError != null);
    expect(library.podcast(show.id)!.refreshError, isNull);
    expect({for (final e in library.episodes(show.id)) e.title}, containsAll(['After it', 'Before it']));

    // Refreshed, it takes the new one.
    await const YouTube().listing(_playlist, [
      {'id': 'private0004', 'title': 'Newest', 'duration_seconds': 600},
      ..._videos,
    ], title: 'With a private one');
    await podcasts.refresh(library.podcast(show.id)!);
    expect(library.podcast(show.id)!.refreshError, isNull);
    expect({for (final e in library.episodes(show.id)) e.title}, containsAll(['Newest', 'After it', 'Before it']));

    await ui.sidebar(Section.library.label);
    appNavigation.openShow(show.id);
    await ui.until('its page', () => find.widgetWithText(EpisodeRow, 'Newest').hitTestable().evaluate().isNotEmpty);
    expect(find.textContaining('Couldn’t refresh this show'), findsNothing);
  },
);
