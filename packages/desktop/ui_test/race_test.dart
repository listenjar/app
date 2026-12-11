// Every device uploads what a feed lacks, at once, and the first audio to land
// stays: one that lands second completes the episode with the first's.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'race@example.com';
const _password = 'correct horse';
const _playlist = 'PLracedraceaaaaaaa';
const _video = 'araced00001';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Raced',
  createdAt: '2026-11-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf('Raced')}',
);

final _first = Uint8List.fromList('the audio that landed first'.codeUnits);

void main() => uiTest(
  'audio another device landed first stays, and the episode is live here too',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: _video, title: 'Two seconds')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
    await backend.land(youTubeVideoUrl(_video), _first);
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    await ui.until('the sync to end', () {
      final status = feeds.feeds.isEmpty ? null : feeds.statusOf(feeds.feeds.single);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return status?.added == 1;
    });
    expect(await ui.backend.audio(youTubeVideoUrl(_video)), _first);
    expect((await feeds.episodes(_feed)).single.byteLength, _first.length);
  },
);
