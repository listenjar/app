// Notifications of new episodes, for the shows the listener turned them on
// for (Podcast.notify, on a show's page and in Settings,
// notifications_page.dart), on this device.
//
// A refresh hands what it found to [tellOfNew] (podcasts.dart), wherever it
// runs: the hourly timer, Android's job with no window, iOS's background
// refresh (schedule.dart). It says nothing while the app is in front, whose
// Listen Now shows them. A notification is a title, a line and one of the
// app's own addresses at its scheme (`listenjar://podcasts/…`, links.dart):
// a tap opens that link, as any link opened with the app (shared_links.dart).
//
// The system asks the listener whether Listenjar may notify only when they
// first turn it on for a show ([askToNotify]), never at a launch.
//
// Each runner posts them, on `listenjar/notifications`: iOS and macOS with
// UserNotifications (Notifications.swift in each Runner/), Windows as toasts
// (windows/runner/notifications.cpp) and Linux through GNotification
// (linux/runner/my_application.cc). Android's Notifications.java is called
// over JNI (android_calls.dart), as its job has no activity to answer a
// channel. A browser has none.
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, ValueNotifier, WidgetsBinding;

import 'addresses.dart';
import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart';
import 'backend/api.dart' show SourceKind;
import 'config.dart' show appScheme;
import 'library.dart';
import 'log.dart';
import 'os.dart';

final _log = Logger('notifications');

const _channel = MethodChannel('listenjar/notifications');

/// Whether this build can notify at all.
const canNotify = !kIsWeb;

/// Whether the system lets Listenjar notify.
enum NotificationAccess {
  on,

  /// The system hasn't asked the listener yet.
  unasked,

  /// The listener said no, or turned them off in the system's settings.
  off,

  /// It may, but iOS won't let it look for new episodes while it isn't open:
  /// Background App Refresh is off.
  asleep,
}

/// What the system last said, for Settings; [readNotificationAccess] asks it.
final notificationAccess = ValueNotifier(NotificationAccess.on);

Future<void> readNotificationAccess() async {
  if (!canNotify) return;
  final said = Platform.isAndroid
    ? (androidNotifies() ? NotificationAccess.on : NotificationAccess.off)
    : NotificationAccess.values.asNameMap()[await _ask<String>('access')];
  if (said != null) notificationAccess.value = said;
}

/// Whether Listenjar may notify, which the system asks the listener the first
/// time.
Future<bool> askToNotify() async {
  if (!canNotify) return false;
  final may = Platform.isAndroid ? await androidAskToNotify() : await _ask<bool>('ask') ?? false;
  await readNotificationAccess();
  return may;
}

/// Opens Listenjar's notifications in the system's settings, or on iOS its
/// Background App Refresh when that is what's off.
Future<void> openNotificationSettings() async =>
  Platform.isAndroid ? androidNotificationSettings() : await _ask<void>('settings');

/// Tells the listener of [added], the episodes a refresh found of one show,
/// if they turned that on for it: of the one that came out, or in one
/// notification of them all. Failing is never the refresh's.
Future<void> tellOfNew(Library library, List<PodcastEpisode> added) async {
  if (!canNotify || added.isEmpty) return;
  final show = library.podcast(added.first.podcastId);
  if (show == null || !show.followed || !show.notify) return;
  if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) return;
  final news = _news(library, show, added);
  if (news.isEmpty) return;
  final newest = news.first;
  final others = news.length - 1;
  final address = others == 0 ? episodeAddress(newest, show) : showAddress(show);
  if (address == null) return;
  _log.info('${news.length} new in show ${show.id}');
  try {
    await _post(
      show.title,
      others == 0 ? newest.title : '${newest.title}, and $others more',
      // The address starts with a slash.
      '$appScheme:/$address',
    );
  } catch (e, stack) {
    _log.warning('Couldn’t notify of show ${show.id}', e, stack);
  }
}

/// Which of [added] came out since [show] last had any, newest first. A feed
/// lists old episodes as new too: its back catalogue, or everything under
/// new guids. What's added to a playlist is new there, whenever it came out.
List<PodcastEpisode> _news(Library library, Podcast show, List<PodcastEpisode> added) {
  final playlist = show.source?.kind == SourceKind.playlist;
  final before = playlist ? null : library.latestBefore(show.id, added);
  bool isNew(PodcastEpisode e) =>
    !e.played && e.live == null && (before == null || (e.publishedAt?.isAfter(before) ?? true));
  int out(PodcastEpisode e) => (e.publishedAt ?? DateTime.now()).millisecondsSinceEpoch;
  return added.where(isNew).toList()..sort((a, b) => out(b).compareTo(out(a)));
}

Future<void> _post(String title, String body, String link) async => Platform.isAndroid
  ? androidNotify(title: title, body: body, link: link)
  : await _ask<void>('show', {'title': title, 'body': body, 'link': link});

/// [method] of the runner's; null without one, as in a UI test that has none.
Future<T?> _ask<T>(String method, [Object? arguments]) async {
  try {
    return await _channel.invokeMethod<T>(method, arguments);
  } on MissingPluginException catch (e) {
    _log.fine('No runner to notify: $e');
  } on PlatformException catch (e) {
    _log.warning('Notifications: $method failed', e);
  }
  return null;
}
