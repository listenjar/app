// A show taken out of the listener's Cloud on another device, which this one
// still lists: the first video the sync has for it finds it gone (the API
// answers 404), and that's the end of it. Nothing of it is counted as failed,
// none of its other videos is tried, and it leaves this device's list.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show FeedPhase;
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'gone@example.com';
const _password = 'correct horse';
const _playlist = 'PLgonefeedgoneaaaa';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'Gone elsewhere',
  createdAt: '2026-12-03T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
);

void main() => uiTest(
  'a show removed from the Cloud on another device stops syncing here at its first video, and leaves',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: 'agonefeed01', title: 'Here from the start')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    final feeds = ui.services.feeds;
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('its one video uploaded', () => feeds.feeds.where((f) => f.id == _feed.id).map(feeds.statusOf).firstOrNull?.added == 1);

    // Another device removes the show; its playlist has more by the next pass.
    final other = await ui.backend.device(email: _email, password: _password);
    await other.removeFeed(_feed.id);
    await const YouTube().playlist(_playlist, const [
      (id: 'agonefeed05', title: 'New five'),
      (id: 'agonefeed04', title: 'New four'),
      (id: 'agonefeed03', title: 'New three'),
      (id: 'agonefeed02', title: 'New two'),
      (id: 'agonefeed01', title: 'Here from the start'),
    ]);

    // What the sync says of the show from here on, until it's off the list.
    var failed = 0;
    void watch() {
      final status = feeds.feeds.where((f) => f.id == _feed.id).map(feeds.statusOf).firstOrNull;
      if (status != null && (status.phase == FeedPhase.failed || status.failed > 0)) failed++;
    }

    feeds.addListener(watch);
    final stopped = <String>[];
    final heard = Logger('sync').onRecord.listen((record) {
      if (record.message.contains('no longer in the Cloud')) stopped.add(record.message);
    });
    // The hourly pass, which asks YouTube before it tells Listenjar anything.
    await feeds.sync();
    await ui.until('the show off this device', () => feeds.feeds.every((f) => f.id != _feed.id));
    feeds.removeListener(watch);
    await heard.cancel();
    expect(stopped, hasLength(1), reason: 'the pass found the show gone, once, for all four new videos');
    expect(failed, 0, reason: 'a show that left is no failure, and nothing tries it again');
  },
);
