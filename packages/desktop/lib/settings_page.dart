// Settings: the Listenjar Cloud account (cloud.dart) and the ways to sign in to it (sign_in_methods.dart), how the player skips and downloads, the space downloads take
// (storage_page.dart), moving shows in and out, updates (updates.dart), support (support.dart), and what the app sends
// where, with the switch for counting its use (analytics.dart).
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:file_selector/file_selector.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import 'cloud.dart' show AccountPanel;
import 'count_prompt.dart' show openWhatIsCounted;
import 'library.dart';
import 'log.dart' show diagnosticLog;
import 'marks.dart';
import 'menu.dart';
import 'now_playing.dart' show speedLabel;
import 'os.dart';
import 'patches.dart';
import 'player.dart' show speeds;
import 'plans.dart' show formatBytes;
import 'shell.dart';
import 'sign_in_methods.dart';
import 'storage_page.dart';
import 'support.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'updates.dart';
import 'video.dart' show showsPictures;

final class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, this.pushed = false});
  final bool pushed;

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final mobile = Platform.isAndroid || Platform.isIOS;
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.account, s.analytics]),
      builder: (context, _) {
        final settings = s.library.settings;
        void set(PlayerSettings next) => s.library.updateSettings(next);
        return PageBody(maxWidth: 720, children: [
          if (pushed) backButton(context, 'Library'),
          pageTitle(context, 'Settings'),
          sectionHeading(context, 'Listenjar Cloud', top: 20),
          const AccountPanel(),
          if (s.account.user case final user?) SignInMethodsSection(key: ValueKey(user.id)),
          sectionHeading(context, 'Playback'),
          _group([
            _choice(
              context,
              'Skip back',
              settings.skipBack.inSeconds,
              const [5, 10, 15, 30],
              (v) => '$v seconds',
              (v) => set(settings.copyWith(skipBack: Duration(seconds: v))),
            ),
            _choice(
              context,
              'Skip forward',
              settings.skipForward.inSeconds,
              const [10, 15, 30, 45, 60],
              (v) => '$v seconds',
              (v) => set(settings.copyWith(skipForward: Duration(seconds: v))),
            ),
            _choice(
              context,
              'Speed',
              settings.speed,
              speeds,
              speedLabel,
              (v) => unawaited(s.player.setSpeed(v)),
            ),
            _toggle(
              context,
              'Headphone buttons skip',
              'Next and previous on headphones, keyboards and the lock screen skip forward and back. Off, they change episodes.',
              settings.remoteSkips,
              (v) => set(settings.copyWith(remoteSkips: v)),
            ),
          ]),
          sectionHeading(context, 'Downloads'),
          _group([
            _toggle(
              context,
              'Download new episodes',
              'Every show you follow downloads its new episodes as they arrive. Each show can also do this on its own.',
              settings.autoDownload,
              (v) => set(settings.copyWith(autoDownload: v)),
            ),
            if (showsPictures)
              _toggle(
                context,
                'Download video',
                'Episodes with a picture download with it, to watch offline. It takes far more storage than the sound.',
                settings.downloadVideo,
                (v) => set(settings.copyWith(downloadVideo: v)),
              ),
            if (mobile)
              _toggle(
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
              () => unawaited(Navigator.of(context).push(pageRoute(const StoragePage(back: 'Settings')))),
            ),
          ]),
          sectionHeading(context, 'Your shows'),
          _group([
            _action(context, 'Import from another podcast app', 'Choose an OPML file it exported.', () => unawaited(importOpml(context))),
            _action(context, 'Export for another podcast app', 'Saves every show you follow as an OPML file.', () => unawaited(exportOpml(context))),
          ]),
          if (updatesSupported) ...[
            sectionHeading(context, 'Updates'),
            const _Updates(),
          ],
          sectionHeading(context, 'Support'),
          _group([
            settingRow(
              context,
              'Email support',
              supportEmail,
              Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(
                  tooltip: 'Copy address',
                  onPressed: () => unawaited(copyText(context, supportEmail, 'Copied $supportEmail.')),
                  icon: const GlyphIcon(Glyphs.copy, size: 20, color: brand.fgSoft),
                ),
                const SizedBox(width: 4),
                const GlyphIcon(Glyphs.external, size: 20, color: brand.fgSoft),
              ]),
              onTap: () => unawaited(contactSupport(context)),
            ),
            _action(
              context,
              'Save a diagnostic log',
              'What the app did lately, searches and episode titles included, for when something doesn’t play. It stays on this device unless you send it to someone.',
              () => unawaited(exportLog(context)),
            ),
          ]),
          sectionHeading(context, 'Privacy'),
          if (s.analytics.available) ...[
            _group([
              _toggle(
                context,
                'Share usage',
                'Tells Listenjar that the app was opened and something played, never what. '
                'Off, what this device shared is deleted.',
                s.analytics.install != null,
                (v) => unawaited(_count(context, v)),
              ),
              _action(
                context,
                'What’s shared',
                'On listenjar.com.',
                () => unawaited(openWhatIsCounted()),
                external: true,
              ),
            ]),
            const SizedBox(height: 14),
          ],
          Text(
            'Your library, your place in each episode and your downloads stay on this device. '
            'The app fetches feeds and audio from each podcast’s host, searches podcasts through Apple’s directory, '
            'and reaches YouTube for YouTube search and videos. '
            '${s.analytics.available
              ? 'It talks to Listenjar when you’re signed in, and while Share usage is on. '
              : 'It talks to Listenjar only when you’re signed in. '}'
            '${patches.value == null
              ? ''
              : 'It gets fixes to itself from Shorebird, which sees a random ID of this install, its version and '
                'whether each fix works. '}'
            '${s.analytics.available
              ? 'No ads or crash reports.'
              : patches.value == null
              ? 'No telemetry, tracing or crash reports.'
              : 'No other telemetry, tracing or crash reports.'}',
            style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.fgSoft),
          ),
        ]);
      },
    );
  }

  Widget _group(List<Widget> rows) => rowsPanel(rows);

  /// What downloads take now, and the limit on them.
  String _storageSummary(Library library) {
    final bytes = storedBytes(library);
    final limit = library.settings.storageLimit;
    final used = bytes == 0 ? 'No downloads on this device' : '${formatBytes(bytes)} of downloads';
    return limit == null ? '$used. Set a limit and what goes on its own.' : '$used, up to ${formatBytes(limit)}.';
  }

  Widget _toggle(BuildContext context, String title, String body, bool value, void Function(bool) onChanged) =>
    _switch(context, title, body, value, onChanged);

  Widget _choice<T>(BuildContext context, String title, T value, List<T> options, String Function(T) label, void Function(T) onChanged) =>
    settingChoice(context, title, null, value, options, label, onChanged);

  Widget _action(BuildContext context, String title, String body, VoidCallback onTap, {bool external = false}) => settingRow(
    context,
    title,
    body,
    external
      ? const GlyphIcon(Glyphs.external, size: 20, color: brand.fgSoft)
      : const GlyphIcon(Glyphs.chevronRight, color: brand.fgSoft),
    onTap: onTap,
  );

  Future<void> _count(BuildContext context, bool yes) async {
    final kept = await Services.of(context).analytics.choose(yes);
    if (!kept && context.mounted) tell(context, 'Couldn’t save that. Try again.');
  }
}

/// Sparkle's, WinSparkle's and Android's update preferences (updates.dart).
/// A build without an update key says so instead.
final class _Updates extends StatelessWidget {
  const _Updates();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: updates,
    builder: (context, state, _) {
      if (state == null) return const SizedBox.shrink();
      final version = state.version.isEmpty ? '' : 'This is version ${state.version}$patchLabel. ';
      if (!state.available) {
        return Text(
          '${version}This build doesn’t update itself: the ones from listenjar.com do.',
          style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.fgSoft),
        );
      }
      final downloads = state.automaticDownloads;
      return rowsPanel([
        settingRow(
          context,
          'Check for updates',
          state.status ?? '${version}Listenjar also looks once a day.',
          const GlyphIcon(Glyphs.chevronRight, color: brand.fgSoft),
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
/// control.
Widget settingRow(BuildContext context, String title, String? body, Widget trailing, {VoidCallback? onTap}) {
  final text = Theme.of(context).textTheme;
  return InkWell(
    borderRadius: BorderRadius.circular(14),
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: text.titleMedium!.copyWith(fontSize: 15)),
            if (body != null) ...[
              const SizedBox(height: 3),
              Text(body, style: text.bodySmall!.copyWith(color: brand.fgSoft, fontSize: 13.5)),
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
        style: brand.button(brand.Tone.quiet, brand.ButtonSize.sm),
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

Future<void> exportOpml(BuildContext context) async {
  final podcasts = Services.of(context).podcasts;
  await _save(context, podcasts.exportOpml(), 'Listenjar.opml', 'text/x-opml', _opml, 'Exported your shows.');
}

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
