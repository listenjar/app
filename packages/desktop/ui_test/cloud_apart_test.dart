// Following and the Cloud are apart: a playlist followed in the Cloud uploads
// its videos and plays Listenjar's copy of them, not YouTube's; taken out of
// the Cloud, it stays followed. Its RSS pill opens its RSS feed sheet, with
// no RSS feed row on the header.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show Podcast, PodcastKind;
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane, opmlExport;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/show_page.dart' show ShowPage;
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart' show SilentSound;

const _email = 'cloud-apart@example.com';
const _password = 'correct horse';
const _playlist = 'PLcloudapartaaaaaa';
const _video = 'acloudapar1';

void main() => uiTest(
  'a playlist followed in the Cloud plays Listenjar’s copy, and taken out it stays followed',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: _video, title: 'Two seconds')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000);
  },
  (ui) async {
    final (library, feeds, player) = (ui.services.library, ui.services.feeds, ui.services.player);
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('the plan', () => ui.services.podcasts.paid() ?? false);

    // Followed in the Cloud from its page: its video uploads.
    await ui.sidebar(Section.library.label);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    final follow = find.byTooltip('Follow').hitTestable();
    await ui.until('the playlist', () => follow.evaluate().isNotEmpty);
    await ui.click(follow);
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow with RSS feed');
    final localFollow = find.widgetWithText(MenuItemButton, 'Follow');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    // RSS plan subscribers see Follow with RSS feed first, with audio-only RSS wording.
    expect(ui.tester.getTopLeft(inCloud).dy, lessThan(ui.tester.getTopLeft(localFollow).dy));
    expect(find.text('Also an audio-only RSS feed for podcast apps'), findsOneWidget);
    await ui.click(inCloud);
    Podcast? show() => library.podcasts.where((p) => p.kind == PodcastKind.youtubeFeed).firstOrNull;
    await ui.until('the upload', () {
      final feed = feeds.cloud.firstOrNull;
      final status = feed == null ? null : feeds.statusOf(feed);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return show() != null && status?.added == 1;
    });
    final pill = find.byTooltip('RSS feed').hitTestable();
    await ui.until('the RSS pill', () => pill.evaluate().isNotEmpty);
    // No inline RSS feed row on the header: the RSS feed lives under the RSS pill.
    expect(find.widgetWithText(TextButton, 'Copy RSS feed link'), findsNothing);
    expect(find.descendant(of: find.byType(ShowPage), matching: find.textContaining('RSS feed')), findsNothing);
    // A show's Play says Play, never one episode's time as if it were the show's.
    expect(find.descendant(of: find.byType(ShowPage), matching: find.text('Play')), findsOneWidget);

    // Its RSS feed link, copied from the RSS feed sheet, which shows it and
    // how to add it to Apple Podcasts.
    await ui.click(pill);
    final copy = find.widgetWithText(FilledButton, 'Copy RSS feed link').hitTestable();
    await ui.until('the RSS feed sheet', () => copy.evaluate().isNotEmpty);
    expect(find.text(feeds.cloud.single.rssUrl!), findsOneWidget);
    expect(find.text('In Apple Podcasts'), findsOneWidget);
    String? copied;
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    await ui.click(copy);
    await ui.until('the RSS feed link copied', () => copied != null);
    expect(copied, feeds.cloud.single.rssUrl);
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);
    await ui.until('Copied, on the button', () => find.widgetWithText(FilledButton, 'Copied').evaluate().isNotEmpty);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the sheet gone', () => find.text('In Apple Podcasts').evaluate().isEmpty);

    // Exported for another podcast app, with the podcasts followed.
    expect(opmlExport(ui.services.podcasts, feeds), contains('xmlUrl="${feeds.cloud.single.rssUrl}"'));

    // Its RSS feed link is also directly in Share.
    final showShare = find.byWidgetPredicate((w) => w is GlassIcon && w.tooltip == 'Share').hitTestable();
    await ui.click(showShare);
    final shareCopy = find.text('Copy RSS feed link').hitTestable();
    await ui.until('Copy RSS feed link in Share', () => shareCopy.evaluate().isNotEmpty);
    copied = null;
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    await ui.click(shareCopy);
    await ui.until('the RSS feed link copied from Share', () => copied != null);
    expect(copied, feeds.cloud.single.rssUrl);
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null);

    // Asked about as the page opened, before the upload: asked again since.
    final stored = await ui.heard(
      'Listenjar’s copy',
      () => ui.services.stored.of(youTubeVideoUrl(_video), CancellationToken()),
      (url) => url != null,
    );
    await player.playEpisode(library.episodes(show()!.id).single);
    await ui.until('it playing', () => player.playing && !player.loading);
    expect(SilentSound.loaded.last, stored);
    await player.stop();

    // Its RSS feed removed from the RSS feed sheet, still followed.
    await ui.click(pill);
    final remove = find.widgetWithText(TextButton, 'Remove RSS feed').hitTestable();
    await ui.until('Remove RSS feed', () => remove.evaluate().isNotEmpty);
    await ui.click(remove);
    final sure = find.descendant(of: find.byType(AlertDialog), matching: find.widgetWithText(TextButton, 'Remove RSS feed'));
    await ui.until('the question', () => sure.evaluate().isNotEmpty);
    await ui.click(sure);
    await ui.until('it out of the Cloud', () => feeds.cloud.isEmpty);
    expect(show()?.followed, isTrue);
    final emptyPill = find.byTooltip('Get RSS feed').hitTestable();
    await ui.until('the RSS pill with no RSS feed', () => emptyPill.evaluate().isNotEmpty);
    // No nagging RSS feed row on the header without one; Get RSS feed lives in the RSS feed sheet.
    expect(find.textContaining('No RSS feed'), findsNothing);
    expect(find.widgetWithText(FilledButton, 'Get RSS feed'), findsNothing);
    await ui.click(emptyPill);
    await ui.until('Get RSS feed in the RSS feed sheet', () => find.widgetWithText(FilledButton, 'Get RSS feed').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Your storage'), findsOneWidget);
    await ui.press(LogicalKeyboardKey.escape);
    await ui.until('the sheet gone', () => find.text('Your storage').evaluate().isEmpty);

    // Without an RSS feed, Share's Get RSS feed opens the same sheet, which
    // gets it and then shows its first upload.
    await ui.click(showShare);
    final sharePut = find.text('Get RSS feed').hitTestable();
    await ui.until('Get RSS feed in Share', () => sharePut.evaluate().isNotEmpty);
    await ui.click(sharePut);
    final get = find.widgetWithText(FilledButton, 'Get RSS feed').hitTestable();
    await ui.until('the RSS feed sheet from Share', () => get.evaluate().isNotEmpty);
    await ui.click(get);
    await ui.until('back in the Cloud from Share', () => feeds.cloud.isNotEmpty);
    await ui.until('the sheet on its RSS feed', () => find.textContaining('RSS feed of').evaluate().isNotEmpty);
  },
);
