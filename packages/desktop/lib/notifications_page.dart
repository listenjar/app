// Settings' Notifications: every show that can bring new episodes, with a
// switch each for whether the system tells the listener of them
// (notifications.dart), the same one a show's own menu has (show_page.dart).
// The shows switched on as the page opened come first, and none moves while
// it's open. Where the system holds the notifications back, it says so, with
// the way to its settings; back from those, it looks again.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'library.dart';
import 'marks.dart';
import 'notifications.dart';
import 'os.dart';
import 'settings_page.dart' show settingRow;
import 'shell.dart';
import 'theme.dart' as brand;
import 'ui.dart';

/// Where a listener turns a show's notifications on, by its name in what's
/// counted (analytics.dart).
enum NotifyFrom {
  /// The note once they follow it (follow_note.dart).
  follow('follow'),

  /// The menu of its page (show_page.dart).
  showMenu('show_menu'),
  settings('settings');

  const NotifyFrom(this.counted);
  final String counted;
}

/// Turns [show]'s notifications on or off, and says whether they are so now.
/// The system may ask the listener first; if they or its settings say no, the
/// show stays quiet, and a toast says where to change that.
Future<bool> setNotify(BuildContext context, Podcast show, bool on, {required NotifyFrom from}) async {
  final Services(:library, :analytics) = Services.of(context);
  if (!on || await askToNotify()) {
    // Gone from the library while the system asked, or on already.
    final now = library.podcast(show.id);
    if (now == null) return false;
    if (now.notify == on) return true;
    library.setNotify(show.id, on);
    if (on) analytics.notificationsTurnedOn(from: from.counted);
    return true;
  }
  if (!context.mounted) return false;
  tell(
    context,
    'Notifications are off for Listenjar.',
    next: SnackBarAction(label: 'Open settings', textColor: brand.accentLight, onPressed: () => unawaited(openNotificationSettings())),
  );
  return false;
}

final class NotificationsPage extends StatefulWidget {
  const NotificationsPage({super.key});

  @override
  State<NotificationsPage> createState() => _NotificationsPageState();
}

final class _NotificationsPageState extends State<NotificationsPage> {
  /// The shows switched on as the page opened.
  Set<int>? _first;

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    unawaited(readNotificationAccess());
    _lifecycle = AppLifecycleListener(onResume: () => unawaited(readNotificationAccess()));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final soft = Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.Surface.of(context).fgSoft);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.podcasts, notificationAccess]),
      builder: (context, _) {
        final able = s.library.podcasts.where(s.podcasts.bringsNew);
        final first = _first ??= {for (final p in able) if (p.notify) p.id};
        final shows = [...able.where((p) => first.contains(p.id)), ...able.where((p) => !first.contains(p.id))];
        return PageBody(
          maxWidth: 720,
          rows: shows.isEmpty
            ? null
            : sliverRowsPanel(
                count: shows.length,
                row: (context, i) => _ShowRow(key: ValueKey(shows[i].id), show: shows[i]),
                indexOf: (key) => switch (shows.indexWhere((p) => ValueKey(p.id) == key)) { -1 => null, final at => at },
              ),
          children: [
            backButton(context, 'Settings'),
            pageTitle(context, 'Notifications'),
            const SizedBox(height: 12),
            if (shows.isEmpty)
              const EmptyState(
                title: 'No shows yet',
                body: 'Follow a podcast, then choose here whether it notifies you of new episodes.',
              )
            else ...[
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Text('Choose the shows that notify you of new episodes on this device. $_when', style: soft),
              ),
              const SizedBox(height: 20),
              if (shows.any((p) => p.notify)) ...?_held(context),
            ],
          ],
        );
      },
    );
  }

  /// When new episodes are looked for (schedule.dart).
  static String get _when => Platform.isIOS
    ? 'iOS decides when Listenjar can check, so some arrive a few hours late.'
    : Platform.isAndroid
    ? 'Listenjar checks about once an hour.'
    : Platform.isLinux
    ? 'Listenjar checks about once an hour while it’s open.'
    : 'Listenjar checks about once an hour, with its window closed too, until you quit it.';

  /// What the system holds back, and the way past it; null while it's nothing.
  List<Widget>? _held(BuildContext context) {
    final access = notificationAccess.value;
    if (access == NotificationAccess.on) return null;
    final (title, body) = switch (access) {
      NotificationAccess.unasked => ('Allow notifications', 'Listenjar needs your permission on this device.'),
      NotificationAccess.asleep => (
        'Background App Refresh is off',
        'Listenjar can check for new episodes only while it’s open. Turn it on in Settings on this device.',
      ),
      _ => ('Notifications are off for Listenjar', 'Turn them on in the settings of this device.'),
    };
    final asks = access == NotificationAccess.unasked;
    return [
      rowsPanel([
        settingRow(
          context,
          title,
          body,
          GlyphIcon(asks ? Glyphs.chevronRight : Glyphs.external, color: brand.Surface.of(context).fgSoft),
          onTap: () => unawaited(asks ? askToNotify() : openNotificationSettings()),
          icon: Glyphs.alert,
        ),
      ]),
      const SizedBox(height: 24),
    ];
  }
}

/// A show and its switch; all of the row switches it.
final class _ShowRow extends StatelessWidget {
  const _ShowRow({super.key, required this.show});
  final Podcast show;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    void change(bool on) => unawaited(setNotify(context, show, on, from: NotifyFrom.settings));
    return MergeSemantics(
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => change(!show.notify),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 10, 10, 10),
          child: Row(children: [
            Artwork(url: show.artworkUrl, title: show.title, size: 48),
            const SizedBox(width: 14),
            Expanded(
              child: Text(show.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: text.titleMedium!.copyWith(fontSize: 15)),
            ),
            const SizedBox(width: 16),
            Switch.adaptive(value: show.notify, onChanged: change, activeTrackColor: brand.accent, activeThumbColor: brand.white),
          ]),
        ),
      ),
    );
  }
}
