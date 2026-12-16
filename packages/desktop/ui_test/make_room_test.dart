// A full Cloud: a second playlist's upload has no room, so it waits and its
// page says the storage is full; Make room takes the first playlist out of
// the Cloud, it stays followed, and the second goes up by itself. A video
// shared alone is in the Cloud too, and Make room, open from the Cloud
// settings at any time, lists it.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/cloud.dart' show AccountPanel;
import 'package:desktop/library.dart' show PodcastKind;
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show AccountCard, SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sync.dart' show PlanLimit;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'make-room@example.com';
const _password = 'correct horse';
const _first = (playlist: 'PLmakeroomfirstaaa', video: 'amakeroom01', title: 'Older talks');
const _second = (playlist: 'PLmakeroomsecondaa', video: 'amakeroom02', title: 'Newer talks');

/// Room for the audio of one of the YouTube mock's videos, not two.
const _limit = 60000;

void main() => uiTest(
  'with the Cloud full an upload waits, and Make room takes a show out so it goes up',
  before: (backend) async {
    for (final p in [_first, _second]) {
      await const YouTube().listing(p.playlist, [{'id': p.video, 'title': 'Two seconds'}], title: p.title);
    }
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: _limit);
  },
  (ui) async {
    final (library, feeds) = (ui.services.library, ui.services.feeds);
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);
    await ui.sidebar(Section.library.label);

    Future<void> followInCloud(String playlist) async {
      appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$playlist')!);
      final follow = find.byTooltip('Follow').hitTestable();
      await ui.until('the playlist', () => follow.evaluate().isNotEmpty);
      await ui.click(follow);
      final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
      await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
      await ui.click(inCloud);
    }

    Feed? feedOf(String title) => feeds.cloud.where((f) => f.title == title).firstOrNull;
    int? added(String title) => switch (feedOf(title)) {
      final feed? => feeds.statusOf(feed)?.added,
      null => null,
    };

    // The first fills the Cloud.
    await followInCloud(_first.playlist);
    await ui.until('the first upload', () => added(_first.title) == 1);
    final size = (await ui.backend.audio(youTubeVideoUrl(_first.video)))!.length;
    expect(size <= _limit && 2 * size > _limit, isTrue, reason: 'the YouTube mock’s audio, $size bytes, fits $_limit bytes once');

    // The second has no room: it waits, and its page says so.
    await followInCloud(_second.playlist);
    await ui.until('the storage full', () => switch (feedOf(_second.title)) {
      final feed? => feeds.statusOf(feed)?.error is PlanLimit && feeds.storageFull,
      null => false,
    });
    expect((feeds.statusOf(feedOf(_second.title)!)!.error! as PlanLimit).storageFull, isTrue);
    final makeRoom = find.widgetWithText(TextButton, 'Make room').hitTestable();
    await ui.until('the notice', () => makeRoom.evaluate().isNotEmpty);

    // Make room lists both, the first holding the audio: out it goes.
    await ui.click(makeRoom);
    final sheet = find.byWidgetPredicate((w) => '${w.runtimeType}' == '_MakeRoomSheet');
    Finder row(String title) => find.ancestor(
      of: find.descendant(of: sheet, matching: find.text(title)),
      matching: find.byWidgetPredicate((w) => w is Row && w.children.any((c) => c is TextButton)),
    );
    await ui.until('both shows', () => row(_first.title).evaluate().isNotEmpty && row(_second.title).evaluate().isNotEmpty);
    await ui.click(find.descendant(of: row(_first.title).first, matching: find.widgetWithText(TextButton, 'Remove')));

    // Room again: the second goes up by itself, and the first stays followed.
    await ui.until('the second upload', () => feedOf(_first.title) == null && added(_second.title) == 1 && !feeds.storageFull);
    expect(await ui.backend.audio(youTubeVideoUrl(_second.video)), isNotNull);
    final first = library.podcasts.where((p) => p.kind == PodcastKind.youtubeFeed && p.title == _first.title).single;
    expect(first.followed, isTrue);

    // A video shared alone, as Share does on a plan with the Cloud, goes in
    // by itself: the second's, already up, so it's live at once. Make room
    // opens from the Cloud settings whenever, full or not, and lists it.
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('Make room closed', () => sheet.evaluate().isEmpty);
    final video = youTubeVideoUrl(_second.video);
    await feeds.add(video, CancellationToken());
    await ui.until('the shared video in the Cloud', () => feeds.cloud.any((f) => f.source?.url == video) && !feeds.storageFull);
    // Past the note that it's following the second, which covers the sidebar.
    await ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);
    // It's an episode in the Cloud and no show: neither the Library nor the
    // sidebar has it.
    final shared = feeds.cloud.firstWhere((f) => f.source?.url == video);
    await ui.sidebar('Library');
    await ui.until('the Library', () => find.text(_first.title).evaluate().isNotEmpty);
    expect(find.byKey(ValueKey('feed ${shared.id}')), findsNothing, reason: 'a shared video is no show in the Library');
    expect(find.text(shared.title), findsNothing, reason: 'a shared video is no show in the sidebar');
    await ui.sidebar('Settings');
    final account = find.byType(AccountCard).hitTestable();
    if (account.evaluate().isNotEmpty) await ui.click(account);
    final fromSettings = find.descendant(of: find.byType(AccountPanel), matching: find.text('Make room'));
    await ui.until('Make room in the Cloud settings', () => fromSettings.evaluate().isNotEmpty);
    await ui.click(fromSettings);
    await ui.until('the shared video listed', () => find.descendant(of: sheet, matching: find.textContaining('Shared video')).evaluate().isNotEmpty);
    expect(library.podcastBySource(video)?.followed ?? false, isFalse, reason: 'a shared video isn’t followed');
  },
);
