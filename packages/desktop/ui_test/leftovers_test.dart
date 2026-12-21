// Audio this device downloads for the listener's Cloud stays on it only
// while it's on its way there. What a feed that left the Cloud, a download
// nothing wrote to for a day, or a rewrite that a quit cut short left behind
// is gone once the next sync starts; what is on its way stays, with its
// rewrite, which another engine may be uploading (Android's background job
// beside the app). The system emptying the caches they're in leaves the next
// sync to make their folder again. None of it,
// nor the episodes kept to play offline, goes into the system's backups: on an
// iPhone, iCloud backed up a gigabyte and a half of it. The partial downloads
// are in the system's caches, and those of earlier versions, in the support
// folder, are gone.
import 'dart:io';

import 'package:desktop/faststart.dart' show rewriteOf;
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/sync.dart' show cloudPartials;
import 'package:desktop/transfer.dart' show Journal;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'harness/harness.dart';

const _email = 'leftovers@example.com';
const _password = 'correct horse';
const _title = 'Leftovers';
final _playlist = 'PLleftovers'.padRight(18, 'a');
const _video = 'aleftover00';
const _later = 'aleftover01';

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: _title,
  createdAt: '2026-12-08T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf(_title)}',
);

/// What earlier runs left, by what the sync's journal knows of it.
final _goneFeed = 'gone/${youTubeVideoUrl('agone000000')}';
final _stale = '${_feed.id}/${youTubeVideoUrl('astale00000')}';
final _underway = '${_feed.id}/${youTubeVideoUrl('aunderway00')}';

void main() => uiTest(
  'audio on its way to the Cloud is deleted once nothing will send it, and stays out of backups',
  before: (backend) async {
    await const YouTube().playlist(_playlist, [(id: _video, title: 'Two seconds')]);
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [_feed],
    );
  },
  (ui) async {
    final support = await getApplicationSupportDirectory();
    final before = File('${support.path}/downloads/${_feed.id}-from-before.part');
    await before.create(recursive: true);
    final journal = await Journal.open(support, cloudPartials);
    expect(journal.directory.path, startsWith((await getApplicationCacheDirectory()).path));
    expect(before.parent.existsSync(), isFalse);
    for (final key in [_goneFeed, _stale, _underway]) {
      journal.begin(key, 'audio');
      journal.file(key).writeAsBytesSync(List.filled(1000, 1));
    }
    journal.file(_stale).setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
    File('${journal.directory.path}/${_feed.id}-cut-short.part.m4a').writeAsBytesSync(List.filled(1000, 2));
    rewriteOf(journal.file(_underway)).writeAsBytesSync(List.filled(1000, 3));
    journal.close();

    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    await ui.until('the sync to end', () {
      final status = feeds.feeds.any((f) => f.id == _feed.id) ? feeds.statusOf(_feed) : null;
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return status?.added == 1;
    });

    final left = journal.directory.listSync().map((f) => f.uri.pathSegments.last).toSet();
    expect(left, {journal.file(_underway).uri.pathSegments.last, rewriteOf(journal.file(_underway)).uri.pathSegments.last});

    await journal.directory.delete(recursive: true);
    await const YouTube().playlist(_playlist, [(id: _later, title: 'Two more seconds'), (id: _video, title: 'Two seconds')]);
    await feeds.sync();
    final again = feeds.statusOf(_feed)!;
    expect((again.added, again.failed), (1, 0), reason: '${again.error}');

    // The folder's own mark, which iCloud's backup reads as Time Machine
    // does: tmutil would say a temporary folder's are left out anyway.
    for (final folder in ['episodes', 'offline']) {
      final mark = await Process.run('xattr', ['-p', 'com.apple.metadata:com_apple_backup_excludeItem', '${support.path}/$folder']);
      expect(mark.exitCode, 0, reason: '$folder: ${mark.stderr}');
    }
  },
);
