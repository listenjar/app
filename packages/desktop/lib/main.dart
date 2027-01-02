// Listenjar: a podcast player first, free and without an account (the
// library, refresh, downloads and playback: library.dart, podcasts.dart,
// downloads.dart, player.dart), and Listenjar RSS beside it for listeners
// who sign in (cloud.dart: their YouTube feeds, synced from this device by
// feeds.dart and sync.dart). Their own feeds play here like any podcast.
// The window is shell.dart. Everything below lives for the process: the
// window, the tray (tray.dart) and the schedule (schedule.dart) share it.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as native show Size;
import 'package:nativeapi_flutter/nativeapi_flutter.dart' show Application, WindowManager;

import 'account.dart';
import 'addresses.dart';
import 'appearance.dart' if (dart.library.js_interop) 'appearance_web.dart';
import 'apple_transcripts.dart';
import 'analytics.dart';
import 'backend/api.dart' show FeedVisibility, Plan;
import 'backend_sync.dart';
import 'browser.dart' if (dart.library.js_interop) 'browser_web.dart' show diagnosticsClient;
import 'cloud_shows.dart';
import 'config.dart';
import 'count_prompt.dart';
import 'diagnostics.dart';
import 'directory.dart';
import 'downloads.dart';
import 'duo.dart';
import 'feeds.dart';
import 'in_app_purchase.dart';
import 'keys.dart';
import 'library.dart';
import 'links.dart' show ChannelTab, channelLink, parseYouTubeLink;
import 'log.dart';
import 'patch_notice.dart' show restartApp;
import 'patches.dart';
import 'platform_start.dart' if (dart.library.js_interop) 'platform_start_web.dart';
import 'player.dart';
import 'podcasts.dart';
import 'schedule.dart';
import 'settings_page.dart' show SettingsPane;
import 'shared_links.dart' show IncomingLinks;
import 'shell.dart';
import 'stored_audio.dart';
import 'theme.dart' as brand;
import 'transcripts.dart';
import 'tray.dart' if (dart.library.js_interop) 'tray_web.dart';
import 'ui.dart';
import 'updates.dart';
import 'watch.dart';
import 'youtube.dart';
import 'youtube_account.dart';

/// [arguments] carry a link on Linux and Windows when one opened the app
/// (shared_links.dart).
Future<void> main([List<String> arguments = const []]) async {
  AppServices? services;
  IncomingLinks? links;
  startLogging(state: () => appState(services, links), control: (parameters) => control(services, parameters));
  // In a browser the address is a path, /podcasts/…, not a #fragment
  // (addresses.dart).
  usePathUrlStrategy();
  _Drawing.start();
  try {
    await preparePlatform();
    unawaited(keepLog());
    links = IncomingLinks(arguments);
    // The YouTube session starts now, so the first search doesn't wait for it.
    final youtube = YouTubeService()..warmUp();
    // A browser gets its YouTube.js with the page, not from the fork's releases.
    if (!kIsWeb) youtube.watchReleases();
    final s = await startServices(youtube);
    Tray.start(s.account, s.feeds, s.library, opened: s.analytics.opened);
    s.watch.windowOpen = windowOpen;
    // The process's, as the tray is: UI tests, which start the rest, report nothing.
    // A release's alone, as counting is: a build from source reports nothing.
    if (currentErrors() case final errors?) Diagnostics(errors, diagnosticsClient(), allowed: () => s.analytics.available).start();
    unawaited(SyncSchedule().start(s.feeds, s.podcasts));
    unawaited(startUpdates());
    unawaited(startPatches());
    services = s;
    runApp(App(links: links, services: s));
  } catch (error, stack) {
    Logger('app').severe('Couldn’t start', error, stack);
    runApp(_CouldNotStart(error));
  }
}

/// Draws on a computer while the window is open, whatever covers it. macOS
/// calls a covered window hidden, and Flutter would build and draw nothing in
/// it till it's seen again. A phone's app draws from resume to pause, as
/// Flutter has it.
final class _Drawing extends WidgetsFlutterBinding {
  static void start() {
    final computer = !kIsWeb && const {TargetPlatform.macOS, TargetPlatform.windows, TargetPlatform.linux}.contains(defaultTargetPlatform);
    // Flutter Driver's start file (test_driver/main.dart) comes with a binding.
    computer && BindingBase.debugBindingType() == null ? _Drawing() : WidgetsFlutterBinding.ensureInitialized();
  }

  @override
  bool get framesEnabled => super.framesEnabled || (rootElement != null && windowOpen());
}

/// What the window shows when the app couldn't start, in place of nothing.
final class _CouldNotStart extends StatelessWidget {
  const _CouldNotStart(this.error);

  final Object error;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Listenjar',
    debugShowCheckedModeBanner: false,
    theme: brand.theme(brand.Palette.paper),
    darkTheme: brand.theme(brand.Palette.ink),
    home: Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Builder(builder: (context) => Text('Listenjar couldn’t start', style: Theme.of(context).textTheme.titleMedium)),
                const SizedBox(height: 8),
                SelectableText('$error'),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// Everything under the window, running. What's the process's, the tray, the
/// schedule and the updater, is [main]'s. [analytics] is this build's unless
/// given.
Future<AppServices> startServices(YouTubeService youtube, {Analytics? analytics}) async {
  final counting = analytics ?? Analytics(currentAnalytics(), asks: asksFirst());
  final account = Account()..install = () => counting.install;
  final feeds = Feeds(account, youtube)..published = counting.synced;
  // The library is the account's that signed in last (Library.owner):
  // signing out empties it, and another account signs in to an empty one.
  // Set before the account restores, which may sign in: a page back from
  // Google or Apple.
  final emptying = Completer<({Library library, Future<void> Function() empty})>();
  account
    ..forgetHere = () async {
      try {
        await (await emptying.future).empty();
      } catch (e, stack) {
        Logger('account').warning('Couldn’t empty the library on signing out', e, stack);
      }
    }
    ..welcome = (user) async {
      final (:library, :empty) = await emptying.future;
      if (library.owner case final owner? when owner != user) await empty();
      library.owner = user;
    };
  unawaited(account.restore());
  final library = await Library.open();
  final downloads = Downloads(library, youtube);
  final directory = PodcastDirectory();
  final podcasts = Podcasts(library, downloads, youtube, directory)..paid = () => account.restoring ? null : account.user?.plan == Plan.paid;
  downloads.mayDownload = (episode, {required video}) async {
    await account.restored();
    return podcasts.mayDownload(episode, video: video);
  };
  var wasPaid = podcasts.paid();
  account.addListener(() {
    if (podcasts.paid() == wasPaid) return;
    wasPaid = podcasts.paid();
    podcasts.planChanged();
  });
  final stored = StoredAudioLookup(account, feeds);
  final player = await Player.start(library, youtube, downloads)
    ..playsOn = ((episode) => !podcasts.playsAlone(episode))
    ..offline = (() => podcasts.offline)
    ..stored = stored.of;
  counting.playing = () => switch (player.current) {
    final e? when player.advancing =>
      (episode: e.id, youtube: e.youtubeId != null, downloaded: e.downloadState == DownloadState.done),
    _ => null,
  };
  player.addListener(counting.played);
  unawaited(counting.start());
  final watch = Watch(player, library);
  final apple = appleTranscripts();
  final transcripts = Transcripts(library, player, youtube, apple: apple?.find, align: apple?.align);
  downloads.downloaded = (episode) => unawaited(transcripts.prefetch(episode));
  unawaited(downloads.start());
  CloudShows(account, feeds, podcasts);
  InAppPurchases.start(account);
  if (InAppPurchases.instance case final store?) player.playedToEnd = store.playedToEnd;
  final sync = BackendSync(account, feeds, podcasts, player);
  var emptied = Future<void>.value();
  emptying.complete((
    library: library,
    // One at a time: signing in may want it while signing out's runs.
    empty: () => emptied = emptied.then((_) {}, onError: (Object _) {}).then((_) async {
      await player.stop();
      await feeds.forget();
      await podcasts.forgetAll();
      await transcripts.tidy();
      await youtube.account.signOut();
    }),
  ));
  // Signed in before the library was anyone's: theirs.
  void own() {
    if (account.user case final user? when library.owner == null) library.owner = user.id;
  }
  account.addListener(own);
  own();
  unawaited(podcasts.refreshAll());
  // Signed in to YouTube: what it refused may work now.
  var toYouTube = youtube.account.state.value;
  youtube.account.state.addListener(() {
    final was = toYouTube;
    toYouTube = youtube.account.state.value;
    if (was is! YouTubeSignedOut || toYouTube is! YouTubeSignedIn) return;
    youtube.warmUpAccount();
    player.signedInToYouTube();
    feeds.syncNow();
    unawaited(podcasts.refreshAll(force: true));
  });
  unawaited(youtube.account.read().then((account) {
    if (account is YouTubeSignedIn) youtube.warmUpAccount();
  }));
  // Back online: what couldn't sync while it was gone syncs now.
  var wasOffline = podcasts.offline;
  podcasts.addListener(() {
    if (podcasts.offline == wasOffline) return;
    wasOffline = podcasts.offline;
    if (!wasOffline) feeds.syncNow();
  });
  return (
    youtube: youtube,
    account: account,
    feeds: feeds,
    sync: sync,
    library: library,
    podcasts: podcasts,
    player: player,
    watch: watch,
    downloads: downloads,
    directory: directory,
    analytics: counting,
    stored: stored,
    transcripts: transcripts,
  );
}

/// What the app is doing, for `ext.listenjar.state` (log.dart). Nothing
/// personal: no email, no names.
Map<String, Object?> appState(AppServices? s, IncomingLinks? links) {
  if (s == null) return {'starting': true};
  final player = s.player;
  final episode = player.current;
  final library = s.library;
  return {
    'account': switch (s.account.user) {
      null => 'signed out',
      final user => {
        'plan': user.plan,
        'cloud': user.storageLimitBytes != null,
        'feeds': [
          for (final f in s.feeds.feeds)
            {'id': f.id, 'kind': f.source?.kind.name ?? 'own', 'sync': s.feeds.statusOf(f)?.phase.name, 'show': s.library.podcasts.where((p) => p.cloudFeedId == f.id).firstOrNull?.id},
        ],
      },
    },
    'player': {
      'episode': episode == null
        ? null
        : {'id': episode.id, 'title': episode.title, 'show': episode.from, 'audio': episode.audioUrl, 'artwork': episode.artwork, 'cover': episode.cover, 'notes': library.description(episode.id).length},
      'playing': player.playing,
      'loading': player.loading,
      'position': '${player.position}',
      'duration': '${player.duration}',
      'speed': player.speed,
      'volume': player.volume,
      'muted': player.muted,
      'sleep': player.sleep?.toString(),
      'problem': player.problem,
      'error': player.error?.toString(),
      'chapters': [for (final c in player.chapters) '${c.start} ${c.title}'],
    },
    'watch': s.watch.state,
    'transcript': {
      'tracks': [for (final t in s.transcripts.tracks) t.key],
      'chosen': s.transcripts.chosen?.key,
      'looking': s.transcripts.looking,
      'fetching': s.transcripts.fetching,
      'error': s.transcripts.error?.toString(),
      'words': s.transcripts.transcript?.words.length,
      'timing': s.transcripts.transcript?.timing.name,
      'aligning': s.transcripts.aligning,
      'stretches': s.transcripts.stretches?.length,
      'captions': library.captions,
      // What's being said: its word, paragraph and the words from it.
      'saying': switch ((s.transcripts.transcript, s.transcripts.at(player.position))) {
        (final t?, final at?) when t.wordAt(at) >= 0 => {
          'word': t.wordAt(at),
          'paragraph': t.paragraphOf(t.wordAt(at)),
          'text': t.text(t.wordAt(at), math.min(t.wordAt(at) + 8, t.words.length)),
        },
        _ => null,
      },
    },
    'upNext': [for (final e in library.queue) e.title],
    // What plays after the episode when Up Next is empty.
    'then': player.following?.title,
    'sync': {'library': s.sync.library, 'syncedAt': s.sync.syncedAt?.toIso8601String(), 'error': s.sync.error?.toString()},
    'following': [
      for (final p in library.podcasts.where((p) => p.followed))
        {'id': p.id, 'title': p.title, 'kind': p.kind.name, 'episodes': library.episodes(p.id).length, if (p.refreshError != null) 'error': p.refreshError},
    ],
    'downloads': [
      for (final e in library.downloads())
        {'title': e.title, 'state': e.downloadState.name, if (e.downloadState == DownloadState.downloading) 'progress': e.downloadProgress},
    ],
    'linksWaiting': [for (final link in links?.waiting ?? const <Uri>[]) '$link'],
    'updates': updatesState(),
    'analytics': s.analytics.state,
    'patches': patchesState(),
    'youtubejs': s.youtube.bundles.state,
    // Pictures (artwork, thumbnails) still on their way to the screen.
    'picturesLoading': PaintingBinding.instance.imageCache.pendingImageCount,
    'scroll': _scrolled,
  };
}

/// `ext.listenjar.control` (log.dart): drives the player for whoever
/// debugs it. The command starts; the answer is the state at that moment.
void control(AppServices? s, Map<String, String> parameters) {
  if (s == null) throw StateError('starting');
  final player = s.player;
  switch (parameters['action']) {
    case 'play':
      // An `episode` (an id), a `show`'s newest (an id), or what's loaded.
      final episode = switch ((int.tryParse(parameters['episode'] ?? ''), int.tryParse(parameters['show'] ?? ''))) {
        (final id?, _) => s.library.episode(id),
        (_, final show?) => s.library.episodes(show).firstOrNull ?? (throw ArgumentError('no episodes in show $show')),
        _ => null,
      };
      unawaited(episode == null ? player.play() : player.playEpisode(episode));
    case 'mute':
      // Silent while it's tested: `on=false` to hear it again.
      unawaited(player.setMuted(parameters['on'] != 'false'));
    case 'transcript':
      // The transcript shown: `retry` its fetch, or `choose` a track by key.
      if (parameters['choose'] case final key?) {
        s.transcripts.choose(s.transcripts.tracks.firstWhere((t) => t.key == key, orElse: () => throw ArgumentError('no transcript $key')));
      } else {
        s.transcripts.retry();
      }
    case 'pause':
      unawaited(player.pause());
    case 'stop':
      unawaited(player.stop());
    case 'seek':
      unawaited(player.seek(Duration(milliseconds: ((double.tryParse(parameters['seconds'] ?? '') ?? 0) * 1000).round())));
    case 'sync':
      // The account, its feeds and the library, with the backend, now.
      unawaited(s.sync.sync());
    case 'refresh':
      unawaited(s.podcasts.refreshAll(force: true));
    case 'add':
      // A YouTube video (`url`) into a podcast of the listener's own:
      // `into` a Cloud feed id or `local:<show id>`; their first in the
      // Cloud if not given.
      final url = parameters['url'] ?? '';
      switch (parameters['into']) {
        case final into? when into.startsWith('local:'):
          final show = s.library.podcast(int.parse(into.substring(6))) ?? (throw ArgumentError('no show $into'));
          final link = parseYouTubeLink(url) ?? (throw ArgumentError('not a YouTube link'));
          unawaited(s.podcasts.addToOwn(show, link, CancellationToken()));
        case final into:
          final feed = (into == null ? s.feeds.own.firstOrNull : s.feeds.feeds.where((f) => f.id == into).firstOrNull)
            ?? (throw StateError('no podcast of your own ${into ?? ''}'));
          unawaited(s.feeds.addVideo(feed, url, CancellationToken()));
      }
    case 'create':
      // A podcast of the listener's own called `title`, in the Cloud if
      // `cloud` is true, else on this device.
      final title = parameters['title'] ?? (throw ArgumentError('title?'));
      if (parameters['cloud'] == 'true') {
        unawaited(s.feeds.create(title));
      } else {
        s.library.createOwn(title);
      }
    case 'video':
      // A YouTube video `url` pasted into Search: looked up, then played.
      final link = parseYouTubeLink(parameters['url'] ?? '') ?? (throw ArgumentError('not a YouTube link'));
      unawaited(() async {
        final token = CancellationToken();
        final found = await (await s.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
        final episode = await s.podcasts.youtubeVideo(
          link,
          token,
          found: found,
        );
        await player.playEpisode(episode);
      }());
    case 'restart':
      // Quits the app and opens it again, as the update notice's button does.
      unawaited(restartApp());
    case 'rss':
      // A podcast's RSS feed (`url`), followed as the directory does.
      final url = Uri.tryParse(parameters['url'] ?? '') ?? (throw ArgumentError('url?'));
      unawaited(s.podcasts.follow(url, CancellationToken()));
    case 'follow':
      // A YouTube playlist or channel `url`, followed on this device.
      final link = parseYouTubeLink(parameters['url'] ?? '') ?? (throw ArgumentError('not a YouTube link'));
      unawaited(s.podcasts.followYouTube(link, TimeoutCancellationToken(const Duration(minutes: 3))));
    case 'unfollow':
      final show = s.library.podcast(int.tryParse(parameters['show'] ?? '') ?? -1) ?? (throw ArgumentError('no show ${parameters['show']}'));
      unawaited(s.podcasts.unfollow(show));
    case 'visibility':
      // A podcast of the listener's own in the Cloud (`feed`, an id) made
      // `public` (a page on listenjar.com) or `private`.
      final feed = s.feeds.feeds.where((f) => f.id == parameters['feed']).firstOrNull
        ?? (throw ArgumentError('no feed ${parameters['feed']}'));
      unawaited(s.feeds.setVisibility(feed, FeedVisibility.fromJson(parameters['to'] ?? 'public')));
    case 'open':
      // A Listenjar `feed` (an id), a `show` (an id), a YouTube `link`, `settings`
      // (on the page its value names, SettingsPane's, if any),
      // `nowPlaying`, `upNext`, a `section` (by name), `plans` (the sheet, titled by its value if any),
      // `newPodcast` (making one, as the Library's button does) or `search`.
      switch (parameters) {
        case {'feed': final id}:
          appNavigation.openFeed(id);
        case {'show': final id}:
          // On its channel's `tab` (ChannelTab's name: playlists…) if given.
          switch ((parameters['tab'], s.library.podcast(int.parse(id))?.source)) {
            case (final tab?, final source?):
              appNavigation.openYouTube(channelLink(source.id, tab: ChannelTab.values.byName(tab)));
            default:
              appNavigation.openShow(int.parse(id));
          }
        case {'link': final url}:
          appNavigation.openYouTube(parseYouTubeLink(url) ?? (throw ArgumentError('not a YouTube link')));
        case {'settings': final pane}:
          appNavigation.openSettings(pane.isEmpty ? null : SettingsPane.values.byName(pane));
        case {'nowPlaying': _}:
          appNavigation.openNowPlaying();
        case {'upNext': _}:
          appNavigation.openUpNext();
        case {'section': final name}:
          // A section of the sidebar's (shell.dart's Section): library, downloads…
          appNavigation.openSection(Section.values.byName(name).path);
        case {'plans': final title}:
          appNavigation.openPlans(title: title.isEmpty ? null : title);
        case {'newPodcast': _}:
          appNavigation.openNewPodcast();
        case {'search': final query}:
          // Search, asking `query` of podcasts, or of YouTube when `youtube`
          // is true.
          appNavigation.openSearch(query: query, youtube: parameters['youtube'] == 'true');
        default:
          throw ArgumentError('open what? feed, show, link, settings, nowPlaying, upNext, section, plans, newPodcast or search');
      }
    case 'watch':
      // The episode's show on its Video tab, or with `to` audio, on Audio;
      // `quality` (lines, or auto) chosen. The F key in Now Playing fills the
      // screen.
      final episode = player.current ?? (throw StateError('nothing is playing'));
      if (parameters['to'] case final to?) unawaited(player.setWatch(episode, to != 'audio'));
      if (parameters['quality'] case final lines?) s.watch.pin(int.tryParse(lines));
    case 'download':
      final episode = s.library.episode(int.tryParse(parameters['episode'] ?? '') ?? -1);
      unawaited(s.downloads.download(
        episode ?? (throw ArgumentError('no episode ${parameters['episode']}')),
        video: bool.tryParse(parameters['video'] ?? ''),
      ));
    case 'drag':
      // A pointer of `kind` (touch, the default, mouse or trackpad) from
      // `x`,`y` by `dx`,`dy` logical pixels over `ms` (default 300).
      double at(String key) => double.tryParse(parameters[key] ?? '') ?? (throw ArgumentError('$key?'));
      final kind = PointerDeviceKind.values.byName(parameters['kind'] ?? 'touch');
      final ms = int.tryParse(parameters['ms'] ?? '') ?? 300;
      unawaited(_drag(Offset(at('x'), at('y')), Offset(at('dx'), at('dy')), Duration(milliseconds: ms), kind));
    case 'scroll':
      // The vertical scroll view under `x`,`y` moved `dy` logical pixels
      // (down is positive): exactly that far, with no fling, unlike a drag,
      // once it's that long (a page just opened may still be filling in).
      double at(String key) => double.tryParse(parameters[key] ?? '') ?? (throw ArgumentError('$key?'));
      _scrolled = 'scrolling';
      unawaited(_scrollBy(Offset(at('x'), at('y')), at('dy')));
    case 'tap':
      // A tap on the button whose tooltip is `label` ("Sleep timer"), or on
      // the text that says it (a tab), at its middle: where it is on this
      // layout, not where a script guesses.
      final label = parameters['label'] ?? (throw ArgumentError('label?'));
      final at = _tooltipCenter(label) ?? (throw ArgumentError('no button "$label" on screen'));
      unawaited(_drag(at, Offset.zero, const Duration(milliseconds: 60), PointerDeviceKind.touch));
    case 'queue':
      // The `count` newest episodes of the `show` (an id) at the end of Up Next.
      final show = int.parse(parameters['show'] ?? (throw ArgumentError('show?')));
      final count = int.tryParse(parameters['count'] ?? '') ?? 3;
      s.library.playLast([for (final e in s.library.episodes(show).take(count)) e.id]);
    case 'key':
      // A `key` (up, down, left, right, space, enter, f, escape, tab or 0 to 9)
      // pressed and let go, to whatever has focus, with Option held when
      // `alt` is true.
      final (physical, logical) = switch (parameters['key']) {
        'up' => (PhysicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowUp),
        'down' => (PhysicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowDown),
        'left' => (PhysicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowLeft),
        'right' => (PhysicalKeyboardKey.arrowRight, LogicalKeyboardKey.arrowRight),
        'space' => (PhysicalKeyboardKey.space, LogicalKeyboardKey.space),
        'enter' => (PhysicalKeyboardKey.enter, LogicalKeyboardKey.enter),
        'f' => (PhysicalKeyboardKey.keyF, LogicalKeyboardKey.keyF),
        'escape' => (PhysicalKeyboardKey.escape, LogicalKeyboardKey.escape),
        'tab' => (PhysicalKeyboardKey.tab, LogicalKeyboardKey.tab),
        // The keyboard's own codes go 1 to 9 and then 0.
        final key? when RegExp(r'^\d$').hasMatch(key) => (
          PhysicalKeyboardKey(PhysicalKeyboardKey.digit1.usbHidUsage + (int.parse(key) + 9) % 10),
          LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + int.parse(key)),
        ),
        final key => throw ArgumentError('key $key? up, down, left, right, space, enter, f, escape, tab or 0 to 9'),
      };
      _press([
        if (parameters['alt'] == 'true') (PhysicalKeyboardKey.altLeft, LogicalKeyboardKey.altLeft),
        (physical, logical),
      ]);
    case 'window':
      // The window resized to `width` × `height` logical pixels, a phone's
      // to see the narrow (phone) layout on a computer: narrower than a
      // person can drag it (MainFlutterWindow.swift), it lets it.
      double at(String key) => double.tryParse(parameters[key] ?? '') ?? (throw ArgumentError('$key?'));
      final window = Application.instance.getPrimaryWindow() ?? WindowManager.instance.getCurrent() ?? (throw StateError('no window'));
      final (width, height) = (at('width'), at('height'));
      final least = window.minimumSize;
      window.minimumSize = native.Size(width: math.min(width, least.width), height: math.min(height, least.height));
      window.setSize(native.Size(width: width, height: height), false);
    case 'signIn':
      // The account of `email`, by its `password`.
      final email = parameters['email'] ?? (throw ArgumentError('email?'));
      unawaited(s.account.signInWithPassword(email, parameters['password'] ?? (throw ArgumentError('password?'))));
    case 'sleep':
      // The sleep timer: in `minutes`, at the episode's `end`, or `off`.
      player.setSleep(switch (parameters) {
        {'minutes': final m} => SleepAt(
          DateTime.now().add(Duration(minutes: int.parse(m))),
          Duration(minutes: int.parse(m)),
        ),
        {'end': _} => const SleepAtEnd(),
        {'off': _} => null,
        _ => throw ArgumentError('sleep how? minutes, end or off'),
      });
    case 'checkout':
      // What the app does as a plan arrives from Stripe Checkout, for the
      // account's plan now: an RSS plan's welcome sheet, or Local YouTube's
      // message.
      s.sync.onCheckoutPlan?.call(s.account.user ?? (throw StateError('signed out')));
    case final action:
      throw ArgumentError(
        'unknown action $action; play, mute, transcript, pause, stop, seek, sync, refresh, add, create, video, restart, '
        'rss, follow, unfollow, visibility, open, watch, download, drag, scroll, tap, queue, key, window, signIn, '
        'sleep or checkout',
      );
  }
}

/// Whether the app's window is open and not minimized, covered or not.
bool windowOpen() {
  final window = Application.instance.getPrimaryWindow() ?? WindowManager.instance.getCurrent();
  return window != null && window.isVisible && !window.isMinimized;
}

/// [keys] down and then up, last first, through the focus tree as a
/// keyboard's would go.
void _press(List<(PhysicalKeyboardKey, LogicalKeyboardKey)> keys) {
  // A window in the background has nothing focused: Flutter parks focus at
  // its root as the window loses it, and a key sent then reaches nothing.
  // Told what the window coming to the front would tell it, Flutter puts
  // focus back where it was, and leaves the window where it is.
  final focus = FocusManager.instance;
  final dispatcher = WidgetsBinding.instance.platformDispatcher;
  final view = dispatcher.implicitView;
  if (focus.primaryFocus == focus.rootScope && view != null) {
    dispatcher.onViewFocusChange?.call(
      ViewFocusEvent(viewId: view.viewId, state: ViewFocusState.focused, direction: ViewFocusDirection.undefined),
    );
    focus.applyFocusChangesIfNeeded();
  }
  // The key message handler is what still routes a key through the focus tree.
  // ignore: deprecated_member_use
  final handler = ServicesBinding.instance.keyEventManager.keyMessageHandler ?? (throw StateError('no key handler'));
  final keyboard = HardwareKeyboard.instance;
  // A key held as the window went to the back (Command, of Command-Tab) stays
  // held for Flutter until the next real key tells it otherwise, and a key
  // sent here would go with it: Escape as Command-Escape, which nothing takes.
  for (final physical in keyboard.physicalKeysPressed.toList()) {
    if (keys.any((k) => k.$1 == physical)) continue;
    final logical = keyboard.lookUpLayout(physical);
    if (logical == null) continue;
    keyboard.handleKeyEvent(KeyUpEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero, synthesized: true));
  }
  for (final event in <KeyEvent>[
    for (final (physical, logical) in keys) KeyDownEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero),
    for (final (physical, logical) in keys.reversed) KeyUpEvent(physicalKey: physical, logicalKey: logical, timeStamp: Duration.zero),
  ]) {
    keyboard.handleKeyEvent(event);
    // ignore: deprecated_member_use
    handler(KeyMessage([event], null));
  }
}

/// Moves a pointer of [kind] from [from] by [by] over [over], as a hand
/// would, one event a frame.
Future<void> _drag(Offset from, Offset by, Duration over, PointerDeviceKind kind) async {
  const device = 9000;
  const pointer = 9000;
  final clock = Stopwatch()..start();
  void send(PointerEvent event) => GestureBinding.instance.handlePointerEvent(event);
  final steps = (over.inMilliseconds / 16).ceil().clamp(1, 1000);
  final step = by / steps.toDouble();
  final trackpad = kind == PointerDeviceKind.trackpad;
  if (kind == PointerDeviceKind.mouse) send(PointerAddedEvent(timeStamp: clock.elapsed, kind: kind, device: device, position: from));
  send(trackpad
    ? PointerPanZoomStartEvent(timeStamp: clock.elapsed, device: device, pointer: pointer, position: from)
    : PointerDownEvent(timeStamp: clock.elapsed, kind: kind, device: device, pointer: pointer, position: from));
  for (var i = 1; i <= steps; i++) {
    await Future<void>.delayed(Duration(microseconds: over.inMicroseconds ~/ steps));
    send(trackpad
      ? PointerPanZoomUpdateEvent(timeStamp: clock.elapsed, device: device, pointer: pointer, position: from, pan: step * i.toDouble(), panDelta: step)
      : PointerMoveEvent(timeStamp: clock.elapsed, kind: kind, device: device, pointer: pointer, position: from + step * i.toDouble(), delta: step));
  }
  send(trackpad
    ? PointerPanZoomEndEvent(timeStamp: clock.elapsed, device: device, pointer: pointer, position: from)
    : PointerUpEvent(timeStamp: clock.elapsed, kind: kind, device: device, pointer: pointer, position: from + by));
  if (kind == PointerDeviceKind.mouse) send(PointerRemovedEvent(timeStamp: clock.elapsed, kind: kind, device: device, position: from + by));
}

/// The middle of the [Tooltip] whose message is [label] that a tap there
/// reaches, in the window's logical pixels. One under a page laid over it
/// (the mini player's, under Now Playing) keeps its last size: a tap at its
/// middle reaches the page instead.
Offset? _tooltipCenter(String label) {
  final boxes = <RenderBox>[];
  void visit(Element element) {
    if (element.widget case Tooltip(message: final text) || Text(data: final text) when text == label) {
      if (element.renderObject case final RenderBox box when box.attached && box.hasSize && !box.size.isEmpty) boxes.add(box);
    }
    element.visitChildElements(visit);
  }
  WidgetsBinding.instance.rootElement?.visitChildElements(visit);
  for (final box in boxes) {
    final at = box.localToGlobal(box.size.center(Offset.zero));
    final hits = HitTestResult();
    WidgetsBinding.instance.hitTestInView(hits, at, WidgetsBinding.instance.platformDispatcher.implicitView?.viewId ?? 0);
    if (hits.path.any((hit) => hit.target == box)) return at;
  }
  return null;
}

/// How the last `scroll` control went, for `ext.listenjar.state`:
/// scrolling, done, or why not.
String? _scrolled;

/// Moves the innermost vertical scroll view under [at] by [dy], waiting up
/// to 30 seconds for it to be long enough.
Future<void> _scrollBy(Offset at, double dy) async {
  for (var tries = 0; tries < 60; tries++) {
    if (_scrollViewAt(at) case final p? when p.hasContentDimensions && (dy < 0 ? p.pixels + dy >= p.minScrollExtent : p.pixels + dy <= p.maxScrollExtent)) {
      p.jumpTo(p.pixels + dy);
      _scrolled = 'done';
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  _scrolled = 'nothing under $at scrolls $dy';
  Logger('control').warning(_scrolled);
}

ScrollPosition? _scrollViewAt(Offset at) {
  final views = <RenderObject, ScrollableState>{};
  void visit(Element e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      if (e.findRenderObject() case final r?) views[r] = e.state as ScrollableState;
    }
    e.visitChildren(visit);
  }
  WidgetsBinding.instance.rootElement?.visitChildren(visit);
  final hits = HitTestResult();
  WidgetsBinding.instance.hitTestInView(hits, at, WidgetsBinding.instance.platformDispatcher.implicitView?.viewId ?? 0);
  // Front to back: the innermost first.
  for (final hit in hits.path) {
    if (views[hit.target]?.position case final p? when p.axis == Axis.vertical) return p;
  }
  return null;
}

typedef AppServices = ({
  YouTubeService youtube,
  Account account,
  Feeds feeds,
  BackendSync sync,
  Library library,
  Podcasts podcasts,
  Player player,
  Watch watch,
  Downloads downloads,
  PodcastDirectory directory,
  Analytics analytics,
  StoredAudioLookup stored,
  Transcripts transcripts,
});

class App extends StatefulWidget {
  const App({super.key, required this.services, required this.links});
  final AppServices services;
  final IncomingLinks links;

  @override
  State<App> createState() => _AppState();
}

/// The app's one Navigation, which `ext.listenjar.control` drives too.
final appNavigation = Navigation();

class _AppState extends State<App> with WidgetsBindingObserver {
  final _navigation = appNavigation;

  // Android asks about updates over the window (updates.dart). Where the law
  // wants it, the app asks to count its use (count_prompt.dart).
  late final _home = UpdatePrompt(child: CountPrompt(child: Shell(links: widget.links)));

  /// A browser's address bar and history, under Flutter's Router.
  late final _router = kIsWeb ? AddressRouter(_home) : null;

  Library get _library => widget.services.library;
  late Appearance _appearance = _library.appearance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _library.addListener(_libraryChanged);
    _dress();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _library.removeListener(_libraryChanged);
    _router?.dispose();
    super.dispose();
  }

  void _libraryChanged() {
    if (_library.appearance == _appearance) return;
    setState(() => _appearance = _library.appearance);
    _dress();
  }

  @override
  void didChangePlatformBrightness() => _dress();

  void _dress() => unawaited(dressWindow(_appearance, isDark: switch (_appearance) {
    Appearance.system => WidgetsBinding.instance.platformDispatcher.platformBrightness == Brightness.dark,
    Appearance.light => false,
    Appearance.dark => true,
  }));

  // macOS's window buttons are the status bar (shell.dart).
  Widget _window(BuildContext context, Widget? child) => windowInsets(
    context,
    DuoWindow(
      child: brand.bars(
        brand.Surface.of(context),
        child: kDebugMode && WidgetsApp.debugAllowBannerOverride ? Banner(message: 'DEBUG', location: BannerLocation.topEnd, child: child!) : child!,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = widget.services;
    final mode = switch (_appearance) {
      Appearance.system => ThemeMode.system,
      Appearance.light => ThemeMode.light,
      Appearance.dark => ThemeMode.dark,
    };
    return Services(
      youtube: s.youtube,
      account: s.account,
      feeds: s.feeds,
      sync: s.sync,
      library: s.library,
      podcasts: s.podcasts,
      player: s.player,
      watch: s.watch,
      downloads: s.downloads,
      directory: s.directory,
      analytics: s.analytics,
      stored: s.stored,
      transcripts: s.transcripts,
      child: NavigationScope(
        navigation: _navigation,
        child: Keys(
          bindings: [(on: const SingleActivator(LogicalKeyboardKey.space, includeRepeats: false), run: () => unawaited(s.player.toggle()), typing: false)],
          child: switch (_router) {
            final router? => MaterialApp.router(
              title: 'Listenjar',
              debugShowCheckedModeBanner: false,
              builder: _window,
              theme: brand.theme(brand.Palette.paper),
              darkTheme: brand.theme(brand.Palette.ink),
              themeMode: mode,
              // At once: the palettes the pages draw with don't fade.
              themeAnimationStyle: AnimationStyle.noAnimation,
              routerDelegate: router,
              routeInformationParser: const AddressParser(),
            ),
            null => MaterialApp(
              title: 'Listenjar',
              debugShowCheckedModeBanner: false,
              builder: _window,
              theme: brand.theme(brand.Palette.paper),
              darkTheme: brand.theme(brand.Palette.ink),
              themeMode: mode,
              themeAnimationStyle: AnimationStyle.noAnimation,
              home: _home,
            ),
          },
        ),
      ),
    );
  }
}
