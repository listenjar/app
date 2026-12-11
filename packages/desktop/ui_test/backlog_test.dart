// A show's backlog never holds up another's sync: put in the Cloud while
// another show's videos download, a playlist whose videos Listenjar has
// already is live at once, without waiting for any of them.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show FeedPhase, FeedSync;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'backlog@example.com';
const _password = 'correct horse';

/// Uploads the video [_shared] first.
const _first = 'PLbacklogfirstaaaa';

/// A backlog that won't download.
const _backlog = 'PLbacklogbacklogaa';

/// Has only [_shared], put in the Cloud while [_backlog] downloads.
const _added = 'PLbacklogaddedaaaa';

const _shared = 'abacklgv001';

final _firstFeed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_first'),
  title: 'Uploaded first',
  createdAt: '2026-12-03T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_first',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_first'),
);

/// More than media connections that never answer could ever let through.
const _silent = 1 << 20;

void main() => uiTest(
  'a show put in the Cloud syncs at once while another’s backlog downloads',
  before: (backend) async {
    const youtube = YouTube();
    await youtube.playlist(_first, const [(id: _shared, title: 'Already uploaded')]);
    await youtube.playlist(_backlog, const [
      (id: 'abacklgb001', title: 'Backlog one'),
      (id: 'abacklgb002', title: 'Backlog two'),
      (id: 'abacklgb003', title: 'Backlog three'),
    ]);
    await youtube.playlist(_added, const [(id: _shared, title: 'Already uploaded')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_firstFeed]);
  },
  (ui) async {
    final feeds = ui.services.feeds;
    FeedSync? status(String id) => feeds.feeds.where((f) => f.id == id).map(feeds.statusOf).firstOrNull;
    bool added(String id, String what) {
      if (status(id)?.failed case final failed? when failed > 0) fail('The sync of $what failed: ${status(id)!.error}');
      return status(id)?.added == 1;
    }

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the video uploaded', () => added(_firstFeed.id, 'the first show'));

    // Its downloads take both turns and never end.
    MediaNetwork.silent = _silent;
    final backlog = await feeds.add('https://www.youtube.com/playlist?list=$_backlog', CancellationToken());
    await ui.until('the backlog downloading', () => MediaNetwork.silent == _silent - 2);

    final meanwhile = await feeds.add('https://www.youtube.com/playlist?list=$_added', CancellationToken());
    await ui.until('the show added meanwhile live', () => added(meanwhile.id, 'the show added meanwhile'));
    expect(status(backlog.id)?.phase, FeedPhase.syncing, reason: 'the backlog downloads still');
    expect(status(backlog.id)?.added, 0);
    MediaNetwork.silent = 0;
  },
);
