// Settings: a short list that opens a page per part (DESIGN.md "Paper
// pages"). The Listenjar account leads it as a card (cloud.dart's
// AccountPanel and the ways to sign in, sign_in_methods.dart, on its page);
// under it how the player plays and downloads (the space downloads take is
// storage_page.dart), which shows notify of new episodes
// (notifications_page.dart), moving shows in and out, on Android whether YouTube
// links tapped in other apps open here (Android's settings say, and
// SharedLinks.java tells), updates (updates.dart), and what the app sends
// where, with the switch for counting its use (analytics.dart). Each row
// says what its page is set to now, where one thing says it. Writing to support (support.dart) and saving a log for it
// are rows of the list itself: they do it at once.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart' show androidSdk;
import 'cloud.dart' show AccountAccess, AccountPanel, accountAvatar;
import 'count_prompt.dart' show openWhatIsCounted, whatIsCounted;
import 'feeds.dart' show Feeds;
import 'library.dart';
import 'log.dart' show diagnosticLog;
import 'marks.dart';
import 'menu.dart';
import 'notifications.dart' show canNotify;
import 'notifications_page.dart';
import 'now_playing.dart' show speedLabel;
import 'os.dart';
import 'patch_notice.dart';
import 'patches.dart';
import 'player.dart' show speeds;
import 'plans.dart' show formatBytes, planName;
import 'podcasts.dart' show Podcasts;
import 'shared_links_native.dart' if (dart.library.js_interop) 'shared_links_web.dart'
  show androidOpensYouTube, androidYouTubeHasLinks, openAndroidLinkSettings;
import 'shell.dart';
import 'sign_in_methods.dart';
import 'sign_in_screens.dart';
import 'storage_page.dart';
import 'support.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'updates.dart';
import 'video.dart' show showsPictures;
import 'youtube_account.dart';

/// Settings' own pages, each opened from a row of its first page, and at
/// `/settings/<name>` (links.dart's settingsPages).
enum SettingsPane {
  account('Listenjar account', Glyphs.channel),
  playback('Playback', Glyphs.gauge),
  downloads('Downloads', Glyphs.download),
  notifications('Notifications', Glyphs.bell),
  appearance('Appearance', Glyphs.sun),
  shows('Import and export', Glyphs.feed),
  youtube('YouTube account', Glyphs.video),
  links('YouTube links', Glyphs.link),
  updates('Updates', Glyphs.downloadCircle),
  privacy('Privacy', Glyphs.shield),

  /// Opened from the account's page, not Settings' first ([over]).
  signInMethods('Sign-in methods', Glyphs.lock);

  const SettingsPane(this.title, this.icon);
  final String title;
  final Glyph icon;

  /// The page it opens from, where that isn't Settings' first.
  SettingsPane? get over => this == signInMethods ? account : null;

  /// Its address.
  String get path => this == signInMethods ? '${account.path}/sign-in-methods' : '/settings/$name';

  /// The pane at [path], if it's one's.
  static SettingsPane? at(String path) =>
    SettingsPane.values.where((pane) => pane.path == path).firstOrNull;
}

/// Settings' first page: the account's card, a row for each pane with
/// what it's set to now, and support's.
final class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.account, s.analytics, s.youtube.account.state, updates, _youTubeLinks]),
      builder: (context, _) {
        void open(SettingsPane pane) => unawaited(Navigator.of(context).push(pageRoute(SettingsPanePage(pane))));
        Widget row(SettingsPane pane, [String? value]) => _paneRow(context, pane, value, () => open(pane));
        final bytes = storedBytes(s.library);
        final version = updates.value?.version ?? '';
        return PageBody(title: 'Settings', maxWidth: 720, children: [
          const UpdateNotice(padding: EdgeInsets.only(top: 12)),
          const SizedBox(height: 12),
          rowsPanel([AccountCard(onTap: () => open(SettingsPane.account))]),
          const SizedBox(height: 24),
          rowsPanel([
            row(SettingsPane.playback, speedLabel(s.library.settings.speed)),
            row(SettingsPane.downloads, bytes == 0 ? null : formatBytes(bytes)),
            if (canNotify)
              row(SettingsPane.notifications, switch (s.library.podcasts.where((p) => p.notify).length) {
                0 => null,
                1 => '1 show',
                final shows => '$shows shows',
              }),
            row(SettingsPane.appearance, _appearanceName(s.library.appearance)),
            row(SettingsPane.shows),
            if (!kIsWeb)
              row(SettingsPane.youtube, switch (s.youtube.account.state.value) {
                YouTubeSignedIn() => 'Signed in',
                YouTubeSignedOut(byYouTube: true) => 'Signed out by YouTube',
                YouTubeSignedOut() || YouTubeUnread() => null,
              }),
            if (Platform.isAndroid) row(SettingsPane.links, _youTubeLinks.value == _YouTubeLinks.here ? 'Open here' : null),
          ]),
          const SizedBox(height: 24),
          rowsPanel([
            if (updatesSupported && updates.value != null) row(SettingsPane.updates, version.isEmpty ? null : version),
            row(SettingsPane.privacy, s.analytics.available && s.analytics.install != null ? 'Sharing usage' : null),
          ]),
          const SizedBox(height: 24),
          _support(context),
          const SizedBox(height: 12),
          const _Version(),
        ]);
      },
    );
  }
}

String _appearanceName(Appearance appearance) => switch (appearance) {
  Appearance.system => 'System',
  Appearance.light => 'Light',
  Appearance.dark => 'Dark',
};

/// What this install runs, under Settings' rows on every platform: iPhone,
/// Linux and the web have no Updates pane to say it. A tap copies it.
final class _Version extends StatefulWidget {
  const _Version();

  @override
  State<_Version> createState() => _VersionState();
}

final class _VersionState extends State<_Version> {
  String? _label;

  @override
  void initState() {
    super.initState();
    patches.addListener(_read);
    _read();
  }

  @override
  void dispose() {
    patches.removeListener(_read);
    super.dispose();
  }

  void _read() => unawaited(() async {
    try {
      final label = await appVersion();
      if (mounted) setState(() => _label = label);
    } on Exception {
      // Where the platform doesn't say, no line.
    }
  }());

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final label = _label;
    if (label == null) return const SizedBox(height: 44);
    return Center(
      child: Tooltip(
        message: 'Copy version',
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(copyText(context, label, 'Copied “$label”.')),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Center(
                widthFactor: 1,
                child: Text(label, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of Settings' first page: the pane's icon and name, what it's set
/// to, and the chevron to its page. Where both don't fit on one line, the
/// value goes under the name.
Widget _paneRow(BuildContext context, SettingsPane pane, String? value, VoidCallback onTap) {
  final p = brand.Surface.of(context);
  final text = Theme.of(context).textTheme;
  return InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 13, 10, 13),
      child: Row(children: [
        GlyphIcon(pane.icon, size: 20, color: p.fg),
        const SizedBox(width: 14),
        Expanded(
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 2,
            children: [
              Text(pane.title, style: text.titleMedium!.copyWith(fontSize: 15)),
              if (value != null)
                Text(
                  value,
                  style: text.bodyMedium!.copyWith(color: p.fgSoft, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
      ]),
    ),
  );
}

/// The Listenjar account at the top of Settings: who is signed in and
/// their plan, or the way to sign in. Either way it opens the account's page.
final class AccountCard extends StatelessWidget {
  const AccountCard({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final account = Services.of(context).account;
    final text = Theme.of(context).textTheme;
    final soft = text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5);
    final user = account.user;
    final (String title, String? body, Color tone) = switch (user) {
      null when account.restoring => ('Signing in…', null, p.fgSoft),
      null => ('Sign in or create an account', 'Whole YouTube channels, your library on every device, and RSS feeds for any podcast app.', p.fgSoft),
      final user => (
        user.name.isEmpty ? user.email : user.name,
        switch ((user.storageLimitBytes, user.storageUsedBytes ?? 0)) {
          (final limit?, final used) => '${planName(user)} · ${formatBytes(used)} of ${formatBytes(limit)}',
          _ => planName(user),
        },
        switch ((user.storageLimitBytes, user.storageUsedBytes ?? 0)) {
          (final limit?, final used) when used >= limit => p.danger,
          _ => p.fgSoft,
        },
      ),
    };
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
        child: Row(children: [
          if (user != null)
            accountAvatar(context, user, size: 48)
          else
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: p.tint, shape: BoxShape.circle),
              child: Center(child: GlyphIcon(Glyphs.channel, size: 24, color: p.link)),
            ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: text.titleMedium!.copyWith(fontSize: 17)),
              if (body != null) ...[
                const SizedBox(height: 3),
                Text(body, style: soft.copyWith(color: tone, fontFeatures: const [FontFeature.tabularFigures()])),
              ],
            ]),
          ),
          const SizedBox(width: 8),
          GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
        ]),
      ),
    );
  }
}

/// One of Settings' panes, on a page of its own over Settings' first.
final class SettingsPanePage extends StatelessWidget {
  const SettingsPanePage(this.pane, {super.key});
  final SettingsPane pane;

  @override
  Widget build(BuildContext context) {
    if (pane == SettingsPane.notifications) return const NotificationsPage();
    if (pane == SettingsPane.signInMethods) return const SignInMethodsPage();
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.account, s.analytics, s.youtube.account.state, _youTubeLinks]),
      builder: (context, _) => pane == SettingsPane.account && s.account.user == null
        ? SignInScreen(account: s.account)
        : PageBody(title: pane.title, back: 'Settings', maxWidth: 720, children: [
        const SizedBox(height: 12),
        ...switch (pane) {
          SettingsPane.account => [
            const AccountPanel(),
            AccountAccess(
              onSignInMethods: () => unawaited(Navigator.of(context).push(pageRoute(const SettingsPanePage(SettingsPane.signInMethods)))),
            ),
          ],
          SettingsPane.playback => _playback(context, s),
          SettingsPane.downloads => _downloads(context, s),
          SettingsPane.appearance => [
            rowsPanel([for (final appearance in Appearance.values) _appearance(context, s.library, appearance)]),
            if (Platform.isMacOS) ...[
              const SizedBox(height: 24),
              rowsPanel([
                _switch(
                  context,
                  'Stay in the Dock',
                  'Listenjar keeps its Dock icon when you close its window. Off, it’s only in the menu bar.',
                  s.library.staysInDock,
                  (v) => s.library.staysInDock = v,
                ),
              ]),
            ],
          ],
          SettingsPane.shows => [
            rowsPanel([
              _action(context, 'Import from another podcast app', 'Choose an OPML file it exported.', () => unawaited(importOpml(context))),
              _action(context, 'Export for another podcast app', 'Saves every podcast you follow, and your RSS feeds, as an OPML file.', () => unawaited(exportOpml(context))),
            ]),
          ],
          // NotificationsPage and SignInMethodsPage, above.
          SettingsPane.notifications || SettingsPane.signInMethods => const [],
          SettingsPane.youtube => _youTube(context, s),
          SettingsPane.links => _links(context),
          SettingsPane.updates => [const _Updates()],
          SettingsPane.privacy => _privacy(context, s),
        },
      ]),
    );
  }

  Widget _appearance(BuildContext context, Library library, Appearance appearance) {
    final chosen = appearance == library.appearance;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: chosen,
      child: settingRow(
        context,
        _appearanceName(appearance),
        appearance == Appearance.system ? 'Light or dark, as this device is.' : null,
        // Its room is kept, so the rows are one height.
        chosen ? GlyphIcon(Glyphs.check, size: 20, color: brand.Surface.of(context).link) : const SizedBox(width: 20, height: 20),
        onTap: () => library.appearance = appearance,
      ),
    );
  }

  List<Widget> _playback(BuildContext context, Services s) {
    final settings = s.library.settings;
    void set(PlayerSettings next) => s.library.updateSettings(next);
    return [
      rowsPanel([
        settingChoice(
          context,
          'Skip back',
          null,
          settings.skipBack.inSeconds,
          const [5, 10, 15, 30],
          (v) => '$v seconds',
          (v) => set(settings.copyWith(skipBack: Duration(seconds: v))),
        ),
        settingChoice(
          context,
          'Skip forward',
          null,
          settings.skipForward.inSeconds,
          const [10, 15, 30, 45, 60],
          (v) => '$v seconds',
          (v) => set(settings.copyWith(skipForward: Duration(seconds: v))),
        ),
        settingChoice(context, 'Speed', null, settings.speed, speeds, speedLabel, (v) => unawaited(s.player.setSpeed(v))),
        _switch(
          context,
          'Headphone buttons skip',
          'Next and previous on headphones, keyboards and the lock screen skip forward and back. Off, they change episodes.',
          settings.remoteSkips,
          (v) => set(settings.copyWith(remoteSkips: v)),
        ),
      ]),
    ];
  }

  List<Widget> _downloads(BuildContext context, Services s) {
    final settings = s.library.settings;
    void set(PlayerSettings next) => s.library.updateSettings(next);
    return [
      rowsPanel([
        _switch(
          context,
          'Download new episodes',
          'Every show you follow downloads its new episodes as they arrive. Each show can also do this on its own.',
          settings.autoDownload,
          (v) => set(settings.copyWith(autoDownload: v)),
        ),
        if (showsPictures)
          _switch(
            context,
            'Download video',
            'Episodes with a picture download with it, to watch offline. It takes far more storage than the sound.',
            settings.downloadVideo,
            (v) => set(settings.copyWith(downloadVideo: v)),
          ),
        if (Platform.isAndroid || Platform.isIOS)
          _switch(
            context,
            'Only on Wi-Fi',
            'New episodes wait for Wi-Fi before they download. Episodes you download yourself go at once.',
            settings.wifiOnly,
            (v) => set(settings.copyWith(wifiOnly: v)),
          ),
        _action(
          context,
          'Storage',
          _storageSummary(s.library),
          () => unawaited(Navigator.of(context).push(pageRoute(const StoragePage(back: 'Downloads')))),
        ),
      ]),
    ];
  }

  /// What downloads take now, and the limit on them.
  String _storageSummary(Library library) {
    final bytes = storedBytes(library);
    final limit = library.settings.storageLimit;
    final used = bytes == 0 ? 'No downloads on this device' : '${formatBytes(bytes)} of downloads';
    return limit == null ? '$used. Set a limit and what goes on its own.' : '$used, up to ${formatBytes(limit)}.';
  }

  /// Whether YouTube links tapped in other apps open here, and if not, the
  /// Android screens that change it, each with a toast that says what to do
  /// there. The YouTube app has those links first, and only the listener can
  /// take them from it; back from its screen with them off, Listenjar's
  /// opens on its own (_youTubeLinks). Android 12 and later have the app
  /// opening a link added in its own Open by default; before, Android asks
  /// which app on the next tap, once YouTube's are off.
  List<Widget> _links(BuildContext context) {
    final p = brand.Surface.of(context);
    final soft = Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft);
    final addsLinks = Platform.isAndroid && androidSdk() >= 31;
    final choose = addsLinks
      ? 'In Listenjar’s Open by default, tap Add link, tick every link, then tap Add.'
      : 'Tap a YouTube link in any app, choose Listenjar, then tap Always.';
    return switch (_youTubeLinks.value) {
      _YouTubeLinks.here => [
        Text('YouTube links you tap in any app open in Listenjar.', style: soft),
        const SizedBox(height: 14),
        rowsPanel([
          _action(
            context,
            'Change this',
            'In Listenjar’s Open by default, on your Android.',
            () => openAndroidLinkSettings(youTube: false),
            external: true,
          ),
        ]),
      ],
      _YouTubeLinks.youTube => [
        Text(
          'YouTube links you tap in other apps open in the YouTube app. To open them in Listenjar instead:',
          style: soft,
        ),
        const SizedBox(height: 14),
        rowsPanel([
          _action(
            context,
            '1. Turn off YouTube’s links',
            addsLinks
              ? 'In YouTube’s Open by default, turn off Open supported links, then come back.'
              : 'In YouTube’s app info, tap Open by default and stop it opening supported links, then come back.',
            _turnOffYouTube,
            external: true,
          ),
          settingRow(
            context,
            '2. Add them to Listenjar',
            addsLinks ? 'Listenjar’s Open by default opens next: tap Add link, tick every link, then tap Add.' : choose,
            const SizedBox.shrink(),
          ),
        ]),
      ],
      _YouTubeLinks.elsewhere => [
        Text('To open YouTube links you tap in other apps in Listenjar:', style: soft),
        const SizedBox(height: 14),
        rowsPanel([
          if (addsLinks)
            _action(context, 'Add them to Listenjar', choose, _addToListenjar, external: true)
          else
            settingRow(context, 'Choose Listenjar', choose, const SizedBox.shrink()),
        ]),
      ],
    };
  }

  /// The listener's own YouTube account (youtube_account.dart).
  List<Widget> _youTube(BuildContext context, Services s) {
    final p = brand.Surface.of(context);
    final (title, body) = switch (s.youtube.account.state.value) {
      YouTubeSignedIn() => ('Signed in to YouTube', 'Listenjar uses it when YouTube won’t play a video otherwise.'),
      YouTubeSignedOut(byYouTube: true) => ('YouTube signed you out', 'Sign in again to play what YouTube shows only to people who are signed in.'),
      YouTubeSignedOut() || YouTubeUnread() => (
        'Sign in if YouTube asks',
        'YouTube works without an account, but may check your age or that you’re not a bot.',
      ),
    };
    final signedIn = s.youtube.account.state.value is YouTubeSignedIn;
    return [
      rowsPanel([
        settingRow(
          context,
          title,
          body,
          signedIn
            ? TextButton(
                style: p.button(brand.Tone.quiet, brand.ButtonSize.md),
                onPressed: () => unawaited(s.youtube.account.signOut()),
                child: const Text('Sign out'),
              )
            : youTubeSignInButton(context, label: 'Sign in'),
        ),
      ]),
      const SizedBox(height: 14),
      Text(
        'You sign in on Google’s own page. Your sign-in stays on this device and goes only to YouTube and Google. '
        'Without YouTube Premium, a video may take up to 45 seconds to start, for as long as its ads would last.',
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft),
      ),
    ];
  }

  List<Widget> _privacy(BuildContext context, Services s) {
    final p = brand.Surface.of(context);
    return [
      if (s.analytics.available) ...[
        rowsPanel([
          _switch(
            context,
            'Share usage',
            'Counts $whatIsCounted. Turning it off deletes what this device shared.',
            s.analytics.install != null,
            (v) => unawaited(_count(context, v)),
          ),
          _action(context, 'What’s shared', 'On listenjar.com.', () => unawaited(openWhatIsCounted()), external: true),
        ]),
        const SizedBox(height: 14),
      ],
      Text(
        'Your library, your place in each episode and your downloads stay on this device. '
        'The app fetches RSS feeds and audio from each podcast’s host, searches podcasts through Apple’s directory '
        '(falling back through Listenjar when Apple can’t be reached), '
        'and reaches YouTube for YouTube search and videos'
        '${s.youtube.account.state.value is YouTubeSignedIn ? ', signed in as you where YouTube asks for it' : ''}. '
        '${s.analytics.available
          ? 'It talks to Listenjar when you’re signed in, while Share usage is on, and when something goes wrong: '
            'the kind of error, never what you play or who you are. '
          : 'It talks to Listenjar only when you’re signed in. '}'
        '${patches.value == null
          ? ''
          : 'It gets fixes to itself from Shorebird, which sees a random ID of this install, its version and '
            'whether each fix works. '}'
        '${s.analytics.available
          ? 'No ads.'
          : patches.value == null
          ? 'No telemetry, tracing or crash reports.'
          : 'No other telemetry, tracing or crash reports.'}',
        style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft),
      ),
    ];
  }

  Future<void> _count(BuildContext context, bool yes) async {
    final kept = await Services.of(context).analytics.choose(yes);
    if (!kept && context.mounted) tell(context, 'Couldn’t save that. Try again.');
  }
}

/// Where a YouTube link tapped in another app goes, on Android.
enum _YouTubeLinks {
  /// Listenjar.
  here,

  /// The YouTube app, which keeps them from Listenjar.
  youTube,

  /// A browser, or Android asks which app.
  elsewhere,
}

/// On Android, where a YouTube link tapped in any app goes (SharedLinks.java);
/// elsewhere, on other systems. Asked again each time the app comes back to
/// the front, as it does from Android's settings: back from the YouTube
/// app's with its links off, Listenjar's opens straight away, the next step.
final ValueNotifier<_YouTubeLinks> _youTubeLinks = () {
  _YouTubeLinks now() => !Platform.isAndroid
    ? _YouTubeLinks.elsewhere
    : androidOpensYouTube()
    ? _YouTubeLinks.here
    : androidYouTubeHasLinks()
    ? _YouTubeLinks.youTube
    : _YouTubeLinks.elsewhere;
  final links = ValueNotifier(now());
  if (Platform.isAndroid) {
    AppLifecycleListener(onResume: () {
      links.value = now();
      if (_fromYouTube && links.value == _YouTubeLinks.elsewhere && androidSdk() >= 31) _addToListenjar();
      _fromYouTube = false;
    });
  }
  return links;
}();

/// The listener went to turn off the YouTube app's links.
var _fromYouTube = false;

void _turnOffYouTube() {
  if (!Platform.isAndroid) return;
  _fromYouTube = true;
  openAndroidLinkSettings(
    youTube: true,
    hint: androidSdk() >= 31
      ? 'Turn off Open supported links, then come back.'
      : 'Tap Open by default and stop it opening supported links, then come back.',
  );
}

void _addToListenjar() {
  if (Platform.isAndroid) openAndroidLinkSettings(youTube: false, hint: 'Tap Add link, tick every link, then tap Add.');
}

/// Writing to support, and saving the log it may ask for.
Widget _support(BuildContext context) {
  final p = brand.Surface.of(context);
  return rowsPanel([
    settingRow(
      context,
      'Email support',
      supportEmail,
      Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          tooltip: 'Copy address',
          onPressed: () => unawaited(copyText(context, supportEmail, 'Copied $supportEmail.')),
          icon: GlyphIcon(Glyphs.copy, size: 20, color: p.fgSoft),
        ),
        const SizedBox(width: 4),
        GlyphIcon(Glyphs.external, size: 20, color: p.fgSoft),
      ]),
      onTap: () => unawaited(contactSupport(context)),
      icon: Glyphs.mail,
    ),
    _action(
      context,
      'Save a diagnostic log',
      'What the app did lately, searches and episode titles included, for when something doesn’t play. It stays on this device unless you send it to someone.',
      () => unawaited(exportLog(context)),
      icon: Glyphs.log,
    ),
  ]);
}

/// A settings row that opens something: a page of its own, or a website.
Widget _action(BuildContext context, String title, String body, VoidCallback onTap, {bool external = false, Glyph? icon}) {
  final p = brand.Surface.of(context);
  return settingRow(
    context,
    title,
    body,
    external
      ? GlyphIcon(Glyphs.external, size: 20, color: p.fgSoft)
      : GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
    onTap: onTap,
    icon: icon,
  );
}

/// Sparkle's, WinSparkle's and Android's update preferences (updates.dart).
/// A build without an update key says so instead.
final class _Updates extends StatelessWidget {
  const _Updates();

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ValueListenableBuilder(
      valueListenable: updates,
      builder: (context, state, _) {
        if (state == null) return const SizedBox.shrink();
        final version = state.version.isEmpty ? '' : 'This is version ${state.version}$patchLabel. ';
        if (!state.available) {
          return Text(
            '${version}This build doesn’t update itself: the ones from listenjar.com do.',
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft),
          );
        }
        final downloads = state.automaticDownloads;
        return rowsPanel([
          settingRow(
            context,
            'Check for updates',
            state.status ?? '${version}Listenjar also looks once a day.',
            GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
            onTap: state.canCheck ? () => unawaited(checkForUpdates()) : null,
          ),
          _switch(
            context,
            'Check automatically',
            Platform.isWindows
              ? 'Looks for a new version every day. A change applies the next time Listenjar starts.'
              : 'Looks for a new version every day.',
            state.automatic,
            (v) => unawaited(setAutomaticUpdates(v)),
          ),
          if (downloads != null)
            _switch(
              context,
              'Install automatically',
              'New versions download in the background and install when Listenjar quits.',
              downloads,
              (v) => unawaited(setAutomaticDownloads(v)),
            ),
        ]);
      },
    );
  }
}

/// A settings row with a switch; the whole row toggles it.
Widget _switch(BuildContext context, String title, String body, bool value, void Function(bool) onChanged) => settingRow(
  context,
  title,
  body,
  Switch.adaptive(
    value: value,
    onChanged: onChanged,
    activeTrackColor: brand.accent,
    activeThumbColor: brand.white,
  ),
  onTap: () => onChanged(!value),
);

/// A row of a settings panel: what it is, a line on what it does, and its
/// control; led by [icon] among rows that have one.
Widget settingRow(BuildContext context, String title, String? body, Widget trailing, {VoidCallback? onTap, Glyph? icon}) {
  final p = brand.Surface.of(context);
  final text = Theme.of(context).textTheme;
  return InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
      child: Row(children: [
        if (icon != null) ...[GlyphIcon(icon, size: 20, color: p.fg), const SizedBox(width: 14)],
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: text.titleMedium!.copyWith(fontSize: 15)),
            if (body != null) ...[
              const SizedBox(height: 3),
              Text(body, style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13.5)),
            ],
          ]),
        ),
        const SizedBox(width: 16),
        trailing,
      ]),
    ),
  );
}

/// A settings row that picks one of [options] from a menu.
Widget settingChoice<T>(
  BuildContext context,
  String title,
  String? body,
  T value,
  List<T> options,
  String Function(T) label,
  void Function(T) onChanged,
) =>
  settingRow(
    context,
    title,
    body,
    Dropdown(
      align: MenuAlign.end,
      items: [
        for (final option in options)
          MenuEntry(label(option), checked: option == value, tabular: true, onPressed: () => onChanged(option)),
      ],
      builder: (context, menu) => TextButton.icon(
        style: brand.Surface.of(context).button(brand.Tone.quiet, brand.ButtonSize.sm),
        onPressed: menu.toggle,
        iconAlignment: IconAlignment.end,
        icon: const GlyphIcon(Glyphs.unfold, size: 18),
        label: Text(label(value), style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()])),
      ),
    ),
  );

const _opml = XTypeGroup(label: 'OPML', extensions: ['opml', 'xml'], uniformTypeIdentifiers: ['public.xml', 'public.data'], mimeTypes: ['text/x-opml', 'text/xml', 'application/xml']);

Future<void> importOpml(BuildContext context) async {
  final podcasts = Services.of(context).podcasts;
  final file = await openFile(acceptedTypeGroups: const [_opml]);
  if (file == null || !context.mounted) return;
  tell(context, 'Importing your shows…');
  try {
    final (followed, failed) = await podcasts.importOpml(utf8.decode(await file.readAsBytes(), allowMalformed: true));
    if (!context.mounted) return;
    tell(context, [
      'Followed $followed ${followed == 1 ? 'show' : 'shows'}.',
      if (failed > 0) '$failed couldn’t be read.',
    ].join(' '));
    unawaited(podcasts.refreshAll(force: true));
  } catch (e) {
    if (context.mounted) tell(context, 'Couldn’t import that file: $e');
  }
}

/// Saves [opmlExport] as a file.
Future<void> exportOpml(BuildContext context) {
  final s = Services.of(context);
  return _save(context, opmlExport(s.podcasts, s.feeds), 'Listenjar.opml', 'text/x-opml', _opml, 'Exported your shows.');
}

/// Every podcast followed, and every Listenjar RSS feed the listener has, as
/// one OPML file for another podcast app.
String opmlExport(Podcasts podcasts, Feeds feeds) => podcasts.exportOpml(hosted: [
  for (final feed in feeds.cloud)
    if (feed.rssUrl case final url?) (title: feed.title, url: url, page: feed.source?.url ?? feed.pageUrl),
]);

const _text = XTypeGroup(label: 'Text', extensions: ['txt'], uniformTypeIdentifiers: ['public.plain-text'], mimeTypes: ['text/plain']);

Future<void> exportLog(BuildContext context) async {
  final log = await diagnosticLog();
  if (!context.mounted) return;
  await _save(context, log, 'Listenjar log.txt', 'text/plain', _text, 'Saved the log.');
}

/// Saves [text] where the listener says.
Future<void> _save(BuildContext context, String text, String name, String mimeType, XTypeGroup type, String saved) async {
  final data = XFile.fromData(utf8.encode(text), mimeType: mimeType, name: name);
  // Phones have no save dialog: the share sheet saves to Files or Drive,
  // or hands the file to another app.
  if (Platform.isAndroid || Platform.isIOS) {
    final box = context.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(ShareParams(
      files: [data],
      fileNameOverrides: [name],
      sharePositionOrigin: box == null ? null : box.localToGlobal(Offset.zero) & box.size,
    ));
    return;
  }
  final where = await getSaveLocation(suggestedName: name, acceptedTypeGroups: [type]);
  if (where == null) return;
  try {
    await data.saveTo(where.path);
    if (context.mounted) tell(context, saved);
  } on FileSystemException catch (e) {
    if (context.mounted) tell(context, 'Couldn’t save that file: ${e.osError?.message ?? e.message}');
  }
}
