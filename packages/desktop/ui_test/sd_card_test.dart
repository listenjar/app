// On a phone with an SD card, the listener picks it in Settings → Storage and
// downloads move there, and back when they pick the phone again. A card
// that's out keeps its downloads: they stream meanwhile, and play from the
// card once it's back. What was deleted while it was out leaves the card
// then.
import 'dart:io';

import 'package:desktop/library.dart' show DownloadState;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/youtube_results.dart' show ResultRow;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _email = 'sd-card@example.com';
const _password = 'correct horse';
const _video = 'asdcard0001';

void main() => uiTest(
  'downloads move to the SD card and back, and stay through the card being out',
  before: (backend) => backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000),
  (ui) async {
    final library = ui.services.library;
    final player = ui.services.player;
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
    final add = find.widgetWithText(MenuItemButton, 'Add to Library');
    await ui.until('the menu', () => add.evaluate().isNotEmpty);
    await ui.click(add);
    Iterable<int> ids() => [
      for (final show in library.podcasts)
        for (final e in library.episodes(show.id)) if (e.youtubeId == _video) e.id,
    ];
    await ui.until('the video in the library', () => ids().isNotEmpty);
    final id = ids().first;
    // Here already, so the download doesn't ask for them: the mock has none.
    library.keepYouTubeChapters(_video, const [(start: Duration.zero, title: 'Hello'), (start: Duration(seconds: 1), title: 'The second second')]);
    await ui.services.downloads.download(library.episode(id)!);
    await ui.until('the download', () {
      final episode = library.episode(id)!;
      if (episode.downloadState == DownloadState.failed) fail('${episode.downloadError}');
      return episode.downloadState == DownloadState.done;
    });
    final path = library.episode(id)!.downloadPath!;
    final onPhone = File('${library.directory.path}/$path');
    expect(onPhone.existsSync(), isTrue);

    // No card, nothing to pick.
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);
    await ui.settings(SettingsPane.downloads);
    await ui.click(find.text('Storage'));
    expect(find.text('Keep downloads on'), findsNothing);

    final card = await ui.card(inside: true);
    final onCard = File('${card.path}/$path');
    await ui.until('the row', () => find.text('Keep downloads on').evaluate().isNotEmpty);
    Future<void> pick(String place) async {
      final row = find.ancestor(of: find.text('Keep downloads on'), matching: find.byType(Row)).first;
      await ui.click(find.descendant(of: row, matching: find.byType(TextButton)));
      final option = find.widgetWithText(MenuItemButton, place);
      await ui.until('the places', () => option.evaluate().isNotEmpty);
      await ui.click(option);
    }

    await pick('SD card');
    await ui.until('the download on the card', () => onCard.existsSync() && !onPhone.existsSync());
    expect(library.downloadFile(library.episode(id)!)!.path, onCard.path);
    expect(library.downloadBytes(library.episode(id)!), onCard.lengthSync(), reason: 'it counts as storage there');

    await player.playEpisode(library.episode(id)!);
    await ui.until('it playing', () => player.playing && !player.loading);
    expect(SilentSound.loaded.last, onCard.uri, reason: 'played from the card');
    await player.stop();

    // The card out: the download stays, and streams.
    await ui.card(inside: false);
    await ui.until('the card missed', () => find.textContaining('The SD card is out').evaluate().isNotEmpty);
    await player.playEpisode(library.episode(id)!);
    await ui.until('it playing', () => player.playing && !player.loading);
    expect(SilentSound.loaded.last.isScheme('file'), isFalse, reason: 'streamed while the card is out');
    expect(library.episode(id)!.downloadPath, path, reason: 'not forgotten');
    await player.stop();

    // Back in, it plays from the card again.
    await ui.card(inside: true);
    await player.playEpisode(library.episode(id)!);
    await ui.until('it playing', () => player.playing && !player.loading);
    expect(SilentSound.loaded.last, onCard.uri);
    await player.stop();

    await pick('This device');
    await ui.until('the download on the phone', () => onPhone.existsSync() && !onCard.existsSync());
    expect(library.cardAway, isFalse);

    // Deleted while the card is out, it leaves the card once it's back.
    await pick('SD card');
    await ui.until('the download on the card', () => onCard.existsSync() && !onPhone.existsSync());
    await ui.card(inside: false);
    await ui.services.downloads.delete(library.episode(id)!);
    expect(library.episode(id)!.downloadState, DownloadState.none);
    expect(onCard.existsSync(), isTrue);
    await ui.card(inside: true);
    await ui.until('the card swept', () => !onCard.existsSync());
  },
);
