// The connection an episode goes up on dies without a word, as a phone's does
// when it sleeps: the upload gives up on it and goes again, where it would
// hold up every sync until the app is started again.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/net.dart' as net;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show FeedPhase;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'silent-upload@example.com';
const _password = 'correct horse';
const _playlist = 'PLsilentuploadaaa';
const _video = 'asilentup01';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Goes up twice',
  createdAt: '2026-12-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
);

void main() => uiTest(
  'an upload whose connection went silent goes again',
  before: (backend) async {
    await const YouTube().playlist(_playlist, [(id: _video, title: 'Sent twice')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    net.silence = const Duration(milliseconds: 500);
    MediaNetwork.silentUploads = 1;
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    await ui.until('the upload to begin', () => MediaNetwork.silentUploads == 0);
    expect(await ui.backend.audio(youTubeVideoUrl(_video)), isNull);
    await ui.until('the sync', () => feeds.statusOf(_feed)?.phase == FeedPhase.upToDate);
    expect(await ui.backend.audio(youTubeVideoUrl(_video)), isNotNull);
  },
);
