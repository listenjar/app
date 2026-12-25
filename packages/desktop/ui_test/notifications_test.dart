// A show notifies of its new episodes once the listener says so, on its page
// or in Settings, which is when the system asks whether Listenjar may: if
// they say no, the show stays quiet, and the toast leads to the system's
// settings. Only the shows they chose notify, of what came out since, while
// the app isn't in front. A tap opens the episode, or the show when several
// came out.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show Podcast;
import 'package:desktop/notifications_page.dart' show NotificationsPage;
import 'package:desktop/settings_page.dart' show SettingsPage, SettingsPane;
import 'package:desktop/show_page.dart' show ShowPage;
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:desktop/ui.dart' show EpisodeSheet;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _loud = 'The loud show';
const _quiet = 'The quiet neighbour';

/// The system, as the Mac's runner answers for it (Notifications.swift).
final class _System {
  var access = 'unasked';
  var saysYes = false;
  final asked = <String>[];
  final shown = <({String title, String body, String link})>[];

  Future<Object?> answer(MethodCall call) async {
    if (call.method != 'show') asked.add(call.method);
    switch (call.method) {
      case 'access':
        return access;
      case 'ask':
        if (access == 'unasked') access = saysYes ? 'on' : 'off';
        return access == 'on';
      case 'show':
        final {'title': title as String, 'body': body as String, 'link': link as String} = call.arguments as Map;
        shown.add((title: title, body: body, link: link));
    }
    return null;
  }
}

void main() => uiTest('The shows a listener chose notify of new episodes', (ui) async {
  final (library, podcasts) = (ui.services.library, ui.services.podcasts);
  final messenger = ui.tester.binding.defaultBinaryMessenger;
  final system = _System();
  const channel = MethodChannel('listenjar/notifications');
  messenger.setMockMethodCallHandler(channel, system.answer);
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<Podcast> follow(String title) => podcasts.follow(ui.podcast.feedOf(title), CancellationToken());
  final (loud, quiet) = (await follow(_loud), await follow(_quiet));
  bool notifies(Podcast show) => library.podcast(show.id)!.notify;

  final entry = find.widgetWithText(MenuItemButton, 'Notify on new episodes');
  Future<void> choose() async {
    await ui.click(find.descendant(of: find.byType(GlassIcon), matching: find.byTooltip('More')).hitTestable());
    await ui.until('the menu', () => entry.evaluate().isNotEmpty);
    await ui.click(entry);
  }

  // Off for every show, and nothing asked of the system, until the listener
  // turns one on. They tell the system no.
  await ui.sidebar(_loud);
  await ui.until('the show', () => find.byType(ShowPage).evaluate().isNotEmpty);
  expect((notifies(loud), notifies(quiet)), (false, false));
  expect(system.asked, isEmpty);
  await choose();
  await ui.until('the toast', () => find.text('Notifications are off for Listenjar.').evaluate().isNotEmpty);
  expect(notifies(loud), isFalse);
  await ui.click(find.text('Open settings'));
  expect(system.asked, contains('settings'));

  // They allow it there, and turn it on again.
  system.access = 'on';
  await choose();
  await ui.until('it on', () => notifies(loud));
  expect(notifies(quiet), isFalse);

  /// Has every show looked for new episodes, with the app behind another, as
  /// its hourly timer does.
  Future<void> check() async {
    await ui.away(() {}, back: false);
    await podcasts.refreshAll(force: true);
  }

  // One of each show's comes out: the chosen one's is told of.
  final first = await ui.podcast.publish(_loud);
  await ui.podcast.publish(_quiet);
  await check();
  expect(library.episodes(quiet.id), hasLength(2));
  expect(system.shown, hasLength(1));
  final one = system.shown.single;
  expect((one.title, one.body), (_loud, first));

  // Nothing new, nothing told; nor of what comes out as they look.
  await podcasts.refreshAll(force: true);
  await ui.back();
  await ui.podcast.publish(_loud);
  await podcasts.refreshAll(force: true);
  expect(library.episodes(loud.id), hasLength(3));
  expect(system.shown, hasLength(1));

  // Two at once are one notification, of the show.
  await ui.podcast.publish(_loud);
  final last = await ui.podcast.publish(_loud);
  await check();
  expect(system.shown, hasLength(2));
  final both = system.shown.last;
  expect((both.title, both.body), (_loud, '$last, and 1 more'));
  await ui.back();

  /// A click on a notification, which the runner hands on as a link.
  Future<void> tap(String link) => messenger.handlePlatformMessage(
    'listenjar/links',
    const StandardMethodCodec().encodeMethodCall(MethodCall('open', link)),
    (_) {},
  );
  await ui.sidebar('Downloads');
  await tap(one.link);
  final sheet = find.descendant(of: find.byType(EpisodeSheet), matching: find.text(first));
  await ui.until('the episode', () => sheet.evaluate().isNotEmpty);
  await ui.press(LogicalKeyboardKey.escape);
  await ui.until('it closed', () => find.byType(EpisodeSheet).evaluate().isEmpty);
  await ui.sidebar('Downloads');
  await tap(both.link);
  await ui.until('the show', () => find.byType(ShowPage).hitTestable().evaluate().isNotEmpty);
  expect(find.byType(EpisodeSheet), findsNothing);

  // Settings says how many shows do, and has a switch for each.
  await ui.sidebar('Settings');
  if (find.byType(SettingsPage).evaluate().isEmpty) await ui.sidebar('Settings');
  expect(find.descendant(of: find.byType(SettingsPage), matching: find.text('1 show')), findsOneWidget);
  await ui.settings(SettingsPane.notifications);
  Finder onPage(Finder what) => find.descendant(of: find.byType(NotificationsPage), matching: what);
  Finder switchOf(String title) => find.descendant(
    of: find.ancestor(of: onPage(find.text(title)), matching: find.byType(MergeSemantics)).first,
    matching: find.byType(Switch),
  );
  bool on(String title) => ui.tester.widget<Switch>(switchOf(title)).value;
  expect((on(_loud), on(_quiet)), (true, false));
  await ui.click(switchOf(_quiet));
  await ui.until('it on', () => on(_quiet));
  await ui.click(switchOf(_loud));
  await ui.until('it off', () => !on(_loud));
  expect((notifies(loud), notifies(quiet)), (false, true));

  // Turned off in the system's settings since, the page says so.
  final held = onPage(find.text('Notifications are off for Listenjar'));
  expect(held, findsNothing);
  await ui.away(() => system.access = 'off');
  await ui.until('the page to say so', () => held.evaluate().isNotEmpty);
  await ui.away(() => system.access = 'on');
  await ui.until('it gone', () => held.evaluate().isEmpty);
});
