// On a plan with the Cloud, the podcasts of the listener's own made on another
// device come here, and the menu that adds a YouTube video to one has them,
// also while the listener is signed out: their shows stay in the library.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'own-podcasts@example.com';
const _password = 'correct horse';
const _podcasts = Podcasts();
const _playlist = 'PLownpodcastsaaaa';

Feed _feed(String title, {Source? source}) => Feed(
  id: source == null ? title : episodeIdOf(source.url),
  title: title,
  createdAt: '2026-11-25T00:00:00Z',
  libraryUrl: source?.url ?? 'listenjar:podcasts/$title',
  inCloud: true,
  source: source,
  episodeCount: 1,
  rssUrl: '${_podcasts.feedOf(title, link: source?.url)}',
  visibility: source == null ? FeedVisibility.private : null,
);

void main() => uiTest(
  'a video can go to the podcasts of the listener’s own made on another device, signed in or out',
  before: (backend) async {
    // Nothing for this device to upload.
    await const YouTube().playlist(_playlist, const []);
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [
        _feed('Talks'),
        _feed('Later'),
        _feed('A playlist', source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist')),
      ],
    );
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();

    /// The rows of the menu holding the video found opens.
    Future<List<String>> menu() async {
      await ui.sidebar(Section.search.label);
      final found = find.byType(ResultRow).hitTestable();
      await ui.until('the video', () => found.evaluate().isNotEmpty);
      await ui.hold(found.first);
      final rows = find.descendant(of: find.byType(MenuItemButton), matching: find.byType(Text));
      await ui.until('the menu', () => rows.evaluate().isNotEmpty);
      return [for (final e in rows.evaluate()) (e.widget as Text).data!];
    }

    Future<void> closeMenu() => ui.press(LogicalKeyboardKey.escape);

    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the shows', () => ui.services.library.podcasts.length == 3);

    await ui.sidebar(Section.search.label);
    await ui.tester.enterText(field, 'https://www.youtube.com/watch?v=aaaaaaaaaaa');
    const rows = ['Add to Library', 'Talks', 'Later', 'New podcast…'];
    expect(await menu(), unorderedEquals(rows));
    await closeMenu();

    await ui.settings(SettingsPane.account);
    await ui.click(find.widgetWithText(TextButton, 'Sign out'));
    await ui.until('to be signed out', () => find.widgetWithText(TextButton, 'Sign in').evaluate().isNotEmpty);

    expect(await menu(), unorderedEquals(rows));
    await ui.click(find.widgetWithText(MenuItemButton, 'Talks'));
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.text('Sign in to add to “Talks”')), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Sign in').hitTestable(), findsOneWidget);
  },
);
