// When the feeds sync and the podcasts refresh on their own: about once an
// hour, with or without a window, on every platform. Each platform only supplies the clock that
// runs the one job, [runSyncJob]:
//
// - macOS, Windows: the process outlives its window (tray.dart), so an
//   hourly timer in it is enough.
// - Android: the OS stops apps it doesn't show, so WorkManager keeps the
//   schedule, across reboots too, and starts the process just for the job
//   when it isn't running, on an engine and isolate of its own (dataSync
//   foreground service, its notification saying so, which may outlast a
//   plain job's ten minutes for a long video). That engine gets every
//   plugin, audio_service's too, whose service would start the app's own
//   engine and all of main() beside the job: Android's App.java holds that
//   off until the app's engine starts its player.
//
// - iOS: the OS suspends the app; it refreshes and syncs when opened and on
//   resume (shell.dart), and while it plays, the hourly timer runs. While the
//   listener follows a show that refreshes, or has an RSS feed of one, iOS
//   also wakes the app when it sees fit, starting it if it isn't running
//   (ios/Runner/BackgroundRefresh.swift): for half a minute now and then,
//   enough to refresh the podcasts, hand iOS the downloads of their new
//   episodes and get on with the feeds; and for the feeds, for minutes while
//   the device isn't in use. A sync under way as the listener leaves the app
//   gets half a minute more. When iOS takes the time back, the sync lets go,
//   and the next one goes on from its partial downloads (Feeds.stop), which
//   iOS wakes the app for once more. Our
//   server has iOS wake the app too, once it sees something new in an RSS
//   feed's show, which goes first (pushes.dart). The feeds' downloads and uploads
//   are iOS's own meanwhile (system_transfers.dart), which wakes the app once
//   they're done.
//
// What refreshes is the same everywhere: every show the listener follows.
// Whether a show notifies (notifications.dart) or downloads its new episodes
// (downloads.dart) says only what becomes of those a refresh finds.
//
// The job never assumes which: it syncs the app's Feeds and refreshes its
// Podcasts when this isolate has them, hands off to the isolate that does
// when another has them, and otherwise opens the kept account and the
// library cold, syncs and refreshes, and closes them again.
import 'dart:async';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:flutter/foundation.dart' show Listenable, kIsWeb, listEquals;
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException, PlatformException;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:workmanager/workmanager.dart';

import 'account.dart';
import 'analytics.dart';
import 'backend/api.dart' show Plan;
import 'config.dart';
import 'download_records.dart';
import 'downloads.dart';
import 'feeds.dart';
import 'library.dart';
import 'log.dart';
import 'os.dart';
import 'podcasts.dart';
import 'pushes.dart';
import 'youtube.dart';

final _log = Logger('schedule');

const _every = Duration(hours: 1);

/// Where the app's Feeds take sync jobs from other isolates of the process.
const _portName = 'listenjar.sync';

/// How long a handed-off job waits for an answer before taking the app's
/// isolate for gone (it ended without unregistering).
const _answer = Duration(seconds: 10);

/// This isolate's app Feeds and Podcasts, once a schedule started with them.
(Feeds, Podcasts)? _app;

abstract interface class SyncSchedule {
  /// This platform's clock.
  factory SyncSchedule() => Platform.isAndroid
    ? _WorkManagerSchedule()
    : Platform.isIOS
    ? WokenSchedule()
    : _TimerSchedule();

  /// Sends this process's sync jobs to [feeds], and has [runSyncJob] run
  /// about every hour from now on, for as long as the platform keeps the
  /// schedule: the process's life on desktop, until the app is uninstalled
  /// on Android. Safe to call on every launch.
  Future<void> start(Feeds feeds, Podcasts podcasts);
}

/// The one thing every platform's clock runs: a sync pass over the feeds,
/// wherever this process keeps them.
Future<void> runSyncJob() async {
  if (_app case (final feeds, final podcasts)?) {
    await Future.wait([feeds.sync(), podcasts.refreshAll(force: true)]);
    return;
  }
  if (IsolateNameServer.lookupPortByName(_portName) case final app?) {
    if (await _handOff(app)) return;
    IsolateNameServer.removePortNameMapping(_portName);
  }
  // Android started the process for this job: the account and its feeds are
  // as they were kept, and nothing is asked of the backend but by the sync.
  // Nor does anything of the job outlive it (download_records.dart). An
  // episode it puts in the listener's RSS feed counts as their use of the app
  // (analytics.dart).
  keepDownloadRecordsHere();
  final youtube = YouTubeService();
  final counting = Analytics(currentAnalytics(), asks: asksFirst());
  final account = Account()..install = () => counting.install;
  final feeds = Feeds(account, youtube)..published = counting.synced;
  final library = await Library.open();
  final downloads = Downloads(library, youtube);
  final podcasts = Podcasts(library, downloads, youtube)..paid = () => account.restoring ? null : account.user?.plan == Plan.paid;
  downloads.mayDownload = (episode, {required video}) async {
    await account.restored();
    return podcasts.mayDownload(episode, video: video);
  };
  try {
    await downloads.start();
    await (account.restoreKept(), counting.startJob()).wait;
    await Future.wait([feeds.sync(), podcasts.refreshAll(force: true)]);
  } finally {
    podcasts.dispose();
    await downloads.close();
    library.dispose();
    feeds.dispose();
    account.dispose();
    await youtube.close();
    await counting.finish();
    counting.dispose();
  }
}

/// Takes jobs from other isolates of this process into [feeds] and
/// [podcasts].
void _serve(Feeds feeds, Podcasts podcasts) {
  if (_app != null) return;
  _app = (feeds, podcasts);
  final port = ReceivePort('sync jobs');
  IsolateNameServer.removePortNameMapping(_portName);
  IsolateNameServer.registerPortWithName(port.sendPort, _portName);
  port.listen((reply) async {
    final to = reply as SendPort;
    to.send(true);
    try {
      await Future.wait([feeds.sync(), podcasts.refreshAll(force: true)]);
    } finally {
      to.send(false);
    }
  });
}

/// Has the isolate behind [app] run the job; false if it doesn't answer.
Future<bool> _handOff(SendPort app) async {
  final reply = ReceivePort();
  final answers = StreamIterator(reply);
  try {
    app.send(reply.sendPort);
    if (!await answers.moveNext().timeout(_answer, onTimeout: () => false)) return false;
    while (await answers.moveNext()) {
      if (answers.current == false) break;
    }
    return true;
  } finally {
    reply.close();
  }
}

base class _TimerSchedule implements SyncSchedule {
  Timer? _timer;

  @override
  Future<void> start(Feeds feeds, Podcasts podcasts) async {
    // A browser tab has no other isolate to hand the job to: it runs here.
    if (kIsWeb) {
      _timer ??= Timer.periodic(_every, (_) => unawaited(Future.wait([feeds.sync(), podcasts.refreshAll(force: true)]).catchError((_) => const <void>[])));
      return;
    }
    _serve(feeds, podcasts);
    _timer ??= Timer.periodic(_every, (_) => unawaited(runSyncJob().catchError((_) {})));
  }
}

/// The timer while the app runs, and iOS waking it while it doesn't.
final class WokenSchedule extends _TimerSchedule {
  static const _channel = MethodChannel('listenjar/refresh');

  /// What iOS was last asked to wake the app for (BackgroundRefresh.swift):
  /// `refresh`, half a minute, and `sync`, minutes.
  List<String>? _asked;

  @override
  Future<void> start(Feeds feeds, Podcasts podcasts) async {
    await super.start(feeds, podcasts);
    // iOS suspends the app again once this answers, or runs out of patience.
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'refresh' when call.arguments != null:
          await feeds.bring((call.arguments as List).cast());
        case 'refresh':
          await Future.wait([feeds.catchUp(), podcasts.refreshAll(force: true).then((_) => podcasts.settled())]);
        case 'transferred':
          await feeds.carryOn();
        case 'stop':
          // Cut short: iOS wakes the app again once it has fetched this, unless
          // it will for a transfer. An episode may be down and not on its way up.
          return feeds.stop() ? '${currentConfig().api.resolve('/healthz')}' : null;
        default:
          throw MissingPluginException();
      }
    });
    bool hasRss() => feeds.cloud.any((f) => f.source != null);
    var had = false;
    var signedIn = feeds.signedIn;
    // The plan pauses YouTube's shows, and [podcasts] says when it changes.
    void ask() {
      final rss = hasRss();
      if (rss && !had) unawaited(letServerWake(feeds));
      had = rss;
      if (signedIn && !feeds.signedIn) unawaited(letNobodyWake());
      signedIn = feeds.signedIn;
      unawaited(_wake([
        if (rss || podcasts.library.podcasts.any((p) => p.refreshes && !podcasts.paused(p))) 'refresh',
        if (rss) 'sync',
      ]));
    }

    Listenable.merge([podcasts.library, podcasts, feeds]).addListener(ask);
    ask();
    AppLifecycleListener(
      onHide: () => unawaited(_stay(feeds)),
      onShow: () {
        if (hasRss()) unawaited(letServerWake(feeds));
      },
    );
  }

  bool _staying = false;

  /// The listener left the app: has iOS let the sync under way go on for as
  /// long as it gives an app that was left.
  Future<void> _stay(Feeds feeds) async {
    if (_staying || !feeds.syncing) return;
    _staying = true;
    try {
      await _channel.invokeMethod<void>('stay');
      await feeds.settled();
      await _channel.invokeMethod<void>('leave');
    } on PlatformException catch (e) {
      _log.warning('iOS won’t let the sync go on', e);
    } finally {
      _staying = false;
    }
  }

  /// Asks iOS to wake the app for what's [wanted], and nothing else. The first
  /// time says that Dart answers from now on, too: iOS may have started the
  /// app to refresh.
  Future<void> _wake(List<String> wanted) async {
    if (listEquals(wanted, _asked)) return;
    _asked = wanted;
    try {
      await _channel.invokeMethod<void>('wake', wanted);
    } on PlatformException catch (e) {
      _log.warning('iOS won’t wake the app', e);
    }
  }
}

final class _WorkManagerSchedule implements SyncSchedule {
  static const _task = 'sync';

  @override
  Future<void> start(Feeds feeds, Podcasts podcasts) async {
    _serve(feeds, podcasts);
    await Workmanager().initialize(_runScheduled);
    await Workmanager().registerPeriodicTask(
      _task,
      _task,
      frequency: _every,
      constraints: Constraints(networkType: NetworkType.connected),
      // Launches don't push the next run back, and change the notification of
      // a task an older version registered.
      existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
      foregroundServiceConfig: ForegroundServiceConfig(
        // Android takes 0, workmanager's default, for no notification, and ends
        // the app for a foreground service without one.
        notificationId: 1,
        notificationTitle: 'Listenjar',
        notificationText: 'Syncing your podcasts',
        notificationChannelId: 'sync',
        notificationChannelName: 'Syncing',
      ),
    );
  }
}

/// Where WorkManager enters Dart, in a fresh engine, possibly in a process
/// it just started.
@pragma('vm:entry-point')
void _runScheduled() {
  Workmanager().executeTask((task, _) async {
    if (task != _WorkManagerSchedule._task) return true;
    try {
      await runSyncJob();
      return true;
    } catch (_) {
      // WorkManager tries again with backoff.
      return false;
    }
  });
}
