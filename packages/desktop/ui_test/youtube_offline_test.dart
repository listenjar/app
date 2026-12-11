// A sync with YouTube that runs while there's no network, as when a laptop
// wakes before its Wi-Fi: it says so, and syncs by itself once there is one.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show FeedPhase;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'youtube-offline@example.com';
const _password = 'correct horse';
const _playlist = 'PLyoutubeofflineaa';
const _video = 'aoffline001';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Synced later',
  createdAt: '2026-11-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf('Synced later')}',
);

void main() => uiTest(
  'a podcast whose sync met no network syncs by itself once it’s back',
  before: (backend) async {
    await const YouTube().playlist(_playlist, [(id: _video, title: 'Uploaded later')]);
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [_feed],
    );
  },
  (ui) async {
    MediaNetwork.gone = true;
    // Connections made before don't outlive it.
    ui.services.youtube.wake();

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    await ui.until('the sync to fail', () => feeds.feeds.isNotEmpty && feeds.statusOf(_feed)?.phase == FeedPhase.failed);
    await ui.until('the podcast in the sidebar', () => find.text(_feed.title).evaluate().isNotEmpty);
    await ui.sidebar(_feed.title);
    await ui.until('the page to say why', () => find.textContaining(RegExp('Offline|Couldn’t sync')).evaluate().isNotEmpty);
    expect(find.text('Offline · syncs when you’re back online'), findsOneWidget);
    expect(find.textContaining('SocketException'), findsNothing);
    expect(feeds.summary, 'Offline · syncs when you’re back online', reason: 'the tray says so too');

    MediaNetwork.gone = false;
    await ui.until('the sync by itself', () => feeds.statusOf(_feed)?.phase == FeedPhase.upToDate);
    expect(await ui.backend.audio(youTubeVideoUrl(_video)), isNotNull);
  },
);
