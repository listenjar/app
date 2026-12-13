// Sharing a show (YouTube playlist, classic podcast, or a podcast of the
// listener's own) opens the Share dialog with its link and source actions;
// the show's More menu holds only listening and library actions, and a podcast
// of the listener's own toggles Public/Private inside Share.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/main.dart' show appNavigation;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:desktop/shell.dart' show Section;
import 'package:desktop/sleeve.dart' show GlassIcon;
import 'package:flutter/services.dart' show SystemChannels;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'show-share@example.com';
const _password = 'correct horse';
const _playlist = 'PLshowshareaaaaaa';
const _video = 'ashowshare1';

void main() => uiTest(
  'show Share dialog holds link, source, and own-podcast visibility actions while More stays focused on library management',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: _video, title: 'One clip')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000);
  },
  (ui) async {
    String? copied;
    ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String?;
      return null;
    });
    addTearDown(() => ui.tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));

    Future<void> clearSnackBar() => ui.until('the note gone', () => find.byType(SnackBar).evaluate().isEmpty);

    final showMore = find.byWidgetPredicate((w) => w is GlassIcon && w.tooltip == 'More').hitTestable();
    final showShare = find.byWidgetPredicate((w) => w is GlassIcon && w.tooltip == 'Share').hitTestable();

    // Unfollowed YouTube playlist: Share opens the Share playlist dialog, and
    // there is no empty More menu at top right.
    await ui.sidebar(Section.library.label);
    appNavigation.openYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_playlist')!);
    await ui.until('the playlist page', () => showShare.evaluate().isNotEmpty);
    expect(showMore, findsNothing, reason: 'no library actions on an unfollowed playlist');

    await ui.click(showShare);
    await ui.until('Share playlist dialog', () => find.text('Share playlist').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Open on YouTube').hitTestable(), findsOneWidget);
    copied = null;
    await ui.click(find.text('Copy link').hitTestable());
    await ui.until('page link copied', () => copied != null);
    expect(Uri.parse(copied!).path, '/podcasts/youtube/playlist/$_playlist');
    await clearSnackBar();

    await ui.click(showShare);
    await ui.until('Share playlist dialog again', () => find.text('Copy YouTube link').hitTestable().evaluate().isNotEmpty);
    copied = null;
    await ui.click(find.text('Copy YouTube link').hitTestable());
    await ui.until('YouTube link copied', () => copied != null);
    expect(copied, 'https://www.youtube.com/playlist?list=$_playlist');
    await clearSnackBar();

    // Classic RSS podcast: Share holds Copy link, Copy RSS feed link, and Open
    // website; More holds only listening & library controls.
    final rssUrl = const Podcasts().feedOf('Classic Show', link: 'https://example.com/classic');
    final classic = await ui.services.podcasts.open(rssUrl, CancellationToken(), follow: true);
    appNavigation.openShow(classic.id);
    await ui.until('the classic podcast page', () => find.text('Classic Show').hitTestable().evaluate().isNotEmpty);

    await ui.click(showShare);
    await ui.until('Share podcast dialog', () => find.text('Share podcast').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Open website').hitTestable(), findsOneWidget);
    copied = null;
    await ui.click(find.text('Copy RSS feed link').hitTestable());
    await ui.until('RSS feed link copied', () => copied != null);
    expect(copied, rssUrl.toString());
    await clearSnackBar();

    await ui.click(showMore);
    await ui.until('More menu', () => find.widgetWithText(MenuItemButton, 'Mark all as played').hitTestable().evaluate().isNotEmpty);
    expect(find.widgetWithText(MenuItemButton, 'Copy page link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Copy RSS feed link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Open website'), findsNothing);
    await ui.press(LogicalKeyboardKey.escape);

    // Sign in and make a podcast of the listener's own (starts Private).
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the sign-in form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));
    await ui.until('signed in', () => ui.services.podcasts.paid() ?? false);

    final ownFeed = await ui.services.feeds.create('My Curated Mix', inCloud: false);
    final ownShow = ui.services.library.ownByFeed(ownFeed.id) ?? ui.services.library.createOwn('My Curated Mix', cloudFeedId: ownFeed.id);
    appNavigation.openShow(ownShow.id);
    await ui.until('own podcast page', () => find.text('My Curated Mix').hitTestable().evaluate().isNotEmpty);

    // No inline visibility or RSS banners on the header; Share is visible while private.
    expect(find.textContaining('Private:'), findsNothing);
    expect(find.textContaining('No RSS feed'), findsNothing);
    expect(showShare, findsOneWidget);

    // More menu has no visibility, copy, or Cloud/RSS rows.
    await ui.click(showMore);
    await ui.until('own More menu', () => find.widgetWithText(MenuItemButton, 'Change artwork').hitTestable().evaluate().isNotEmpty);
    expect(find.widgetWithText(MenuItemButton, 'Public'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Copy page link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Copy link'), findsNothing);
    expect(find.widgetWithText(MenuItemButton, 'Put in Cloud to get one'), findsNothing);
    await ui.press(LogicalKeyboardKey.escape);

    // Inside Share: Public toggle is off and Copy link is disabled until turned on.
    await ui.click(showShare);
    await ui.until('own Share dialog', () => find.text('Public on listenjar.com').hitTestable().evaluate().isNotEmpty);
    expect(find.text('Open on listenjar.com'), findsNothing);
    expect(ui.tester.widget<TextButton>(find.widgetWithText(TextButton, 'Copy link')).onPressed, isNull);

    // Turning Public on updates the dialog live and unlocks sharing.
    await ui.click(find.text('Public on listenjar.com').hitTestable());
    await ui.until('Public turned on', () => find.text('Open on listenjar.com').hitTestable().evaluate().isNotEmpty);
    expect(ui.services.feeds.feeds.where((f) => f.id == ownFeed.id).single.visibility, FeedVisibility.public);

    copied = null;
    await ui.click(find.text('Copy link').hitTestable());
    await ui.until('own page link copied', () => copied != null);
    expect(copied, ui.services.feeds.feeds.where((f) => f.id == ownFeed.id).single.pageUrl);
    await clearSnackBar();

    // Turning Public back off returns it to Private cleanly.
    await ui.click(showShare);
    await ui.until('own Share dialog open', () => find.text('Open on listenjar.com').hitTestable().evaluate().isNotEmpty);
    await ui.click(find.text('Public on listenjar.com').hitTestable());
    await ui.until('Public turned off', () => find.text('Open on listenjar.com').evaluate().isEmpty);
    expect(ui.services.feeds.feeds.where((f) => f.id == ownFeed.id).single.visibility, FeedVisibility.private);
  },
);
