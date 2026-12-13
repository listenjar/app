// Following and the Cloud are apart: a playlist followed in the Cloud uploads
// its videos and plays Listenjar's copy of them, not YouTube's; taken out of
// the Cloud, it stays followed. Its Cloud circle holds its Cloud and RSS feed
// actions, with no RSS feed row on the header.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show Podcast, PodcastKind;
import 'package:desktop/links.dart' show parseYouTubeLink, youTubeVideoUrl;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/show_page.dart' show ShowPage;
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
    final inCloud = find.widgetWithText(MenuItemButton, 'Follow in Cloud');
    await ui.until('the choices', () => inCloud.evaluate().isNotEmpty);
    // Each choice says what it gives: only the Cloud's has a RSS feed link.
    expect(find.text('Also an audio RSS feed for any podcast app'), findsOneWidget);
    await ui.click(inCloud);
    Podcast? show() => library.podcasts.where((p) => p.kind == PodcastKind.youtubeFeed).firstOrNull;
    await ui.until('the upload', () {
      final feed = feeds.cloud.firstOrNull;
      final status = feed == null ? null : feeds.statusOf(feed);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return show() != null && status?.added == 1;
    });
    final cloudCircle = find.byTooltip('In your Cloud').hitTestable();
    await ui.until('the Cloud circle filled', () => cloudCircle.evaluate().isNotEmpty);
    // No inline RSS feed row on the header: Cloud & RSS live under the Cloud circle.
    expect(find.widgetWithText(TextButton, 'Copy RSS feed link'), findsNothing);
    expect(find.descendant(of: find.byType(ShowPage), matching: find.textContaining('RSS feed')), findsNothing);

    // Its RSS feed link, copied from the Cloud menu.
    await ui.click(cloudCircle);
    final copy = find.widgetWithText(MenuItemButton, 'Copy RSS feed link').hitTestable();
    await ui.until('the Cloud menu', () => copy.evaluate().isNotEmpty);
    String? copied;
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    await ui.click(copy);
    await ui.until('the RSS feed link copied', () => copied != null);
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

    // Out of the Cloud via the Cloud menu, still followed.
    await ui.click(cloudCircle);
    final remove = find.widgetWithText(MenuItemButton, 'Remove from Cloud').hitTestable();
    await ui.until('Remove from Cloud', () => remove.evaluate().isNotEmpty);
    await ui.click(remove);
    final sure = find.widgetWithText(TextButton, 'Remove from Cloud');
    await ui.until('the question', () => sure.evaluate().isNotEmpty);
    await ui.click(sure);
    await ui.until('it out of the Cloud', () => feeds.cloud.isEmpty);
    expect(show()?.followed, isTrue);
    final emptyCloud = find.byTooltip('Listenjar Cloud').hitTestable();
    await ui.until('the Cloud circle empty', () => emptyCloud.evaluate().isNotEmpty);
    // No nagging RSS feed row on the header out of the Cloud; Put in Cloud lives in the Cloud menu.
    expect(find.textContaining('No RSS feed'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Put in Cloud'), findsNothing);
    await ui.click(emptyCloud);
    await ui.until('Put in Cloud in the Cloud menu', () => find.widgetWithText(MenuItemButton, 'Put in Cloud').hitTestable().evaluate().isNotEmpty);
  },
);
