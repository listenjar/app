// Links shared to Listenjar from other apps, and what it does with them.
//
// Each platform's runner holds them until Dart takes them: Android's share
// sheet and links opened with the app wait in SharedLinks.java, which Dart
// calls over JNI; a `<scheme>://open?url=…` link waits in SharedLinks.swift
// on iOS, over FFI, and in macOS's runner, on the `listenjar/links` channel.
// Linux and Windows pass a link as an argument: a first launch's to main(),
// a second launch's on that channel.
//
// A YouTube video, channel or playlist opens, for anyone to look at and play
// from; following a channel or playlist there takes a paid plan, and so does
// adding a video to a podcast of the listener's own. Any other link goes to
// search, which knows podcast feeds. Local YouTube pays for everything on
// this device; what goes to the Cloud takes Cloud 10 GB or 100 GB
// (mayUseCloud). An Apple Podcasts link opens its show, and the episode it
// names, through Apple's directory. Links in show notes open here too
// (openWebLink), or in the browser, and so does the channel a video or a
// playlist is from (openChannelOf, openChannelOfShow).
import 'dart:async';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart';
import 'package:jni/jni.dart';
import 'package:objective_c/objective_c.dart' as objc;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'backend/api.dart' show Feed, SourceKind;
import 'library.dart' show Podcast, PodcastEpisode, PodcastKind;
import 'config.dart' show appScheme;
import 'links.dart';
import 'log.dart';
import 'plans.dart' show askNewPodcast, hasCloud, isPaid, showPlans;
import 'runner_ios.g.dart' as ios;
import 'shared_links.g.dart' as android;
import 'sync.dart' show PlanLimit;
import 'theme.dart' as brand;
import 'ui.dart';
import 'youtube.dart' show SearchResult;

final _log = Logger('links');

/// The link waiting for the window to act on it: only the latest, as a
/// newer share replaces one not opened yet (and the shell closes the
/// question of one being opened).
final class IncomingLinks extends ChangeNotifier {
  IncomingLinks(List<String> arguments) {
    for (final argument in arguments) {
      _take(argument);
    }
    if (Platform.isAndroid) {
      _listenAndroid();
    } else if (Platform.isIOS) {
      _listenIOS();
    } else {
      _listenChannel();
    }
  }

  static const _channel = MethodChannel('listenjar/links');
  Uri? _waiting;

  // SharedLinks.java pings from the activity, on the main thread, which is
  // also the UI thread: the ping comes here as a message (async), after the
  // activity's callback returns. take() is quick enough for that thread.
  void _listenAndroid() {
    void arrived() {
      final links = android.SharedLinks.take()!;
      for (final link in links.asDart()) {
        _take(link!.toDartString(releaseOriginal: true));
      }
      links.release();
    }

    android.SharedLinks.listen(android.SharedLinks$Listener.implement(
      android.$SharedLinks$Listener(arrived: arrived, arrived$async: true),
    ));
  }

  // SharedLinks.swift pings on the main thread, which is the UI thread; the
  // ping comes here as a message, after the scene callback returns.
  void _listenIOS() {
    ios.LJSharedLinks.listen(ios.ObjCBlock_ffiVoid.listener(() {
      for (final link in ios.LJSharedLinks.take().asDart()) {
        _take(objc.NSString.as(link).toDartString());
      }
    }, keepIsolateAlive: false));
  }

  // macOS's runner, and a second launch on Linux and Windows.
  void _listenChannel() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'open' && call.arguments is String) _take(call.arguments as String);
    });
    // Links the runner held until this side listened.
    unawaited(_channel.invokeListMethod<String>('pending').then(
      (links) => links?.forEach(_take),
      onError: (Object _) {}, // No runner side on this platform.
    ));
  }

  Uri? next() {
    final link = _waiting;
    _waiting = null;
    return link;
  }

  List<Uri> get waiting => [?_waiting];

  void _take(String text) {
    final link = linkIn(text);
    _log.fine('Received “$text”${link == null ? ': no link in it' : ''}');
    if (link != null) {
      _waiting = link;
      notifyListeners();
    }
  }
}

/// The web link in [text]: a link, a `<scheme>://open?url=…` wrapper, or
/// the first link in shared text ("Watch this: https://youtu.be/…").
Uri? linkIn(String text) {
  final match = RegExp(r'[a-z][a-z0-9+.-]*://\S+', caseSensitive: false).firstMatch(text);
  if (match == null) return null;
  final uri = Uri.tryParse(match[0]!);
  if (uri == null) return null;
  if (uri.scheme == appScheme) {
    // Sign-in brings the window back; signin.dart handles the rest.
    if (uri.host != 'open') return null;
    return switch (uri.queryParameters['url']) {
      final inner? => linkIn(inner),
      null => null,
    };
  }
  return uri.scheme == 'http' || uri.scheme == 'https' ? uri : null;
}

/// Opens [link], as the rules at the top of this file say.
Future<void> openLink(BuildContext context, Uri link) async {
  if (parseApplePodcastsLink(link.toString()) case final apple?) {
    await openApplePodcasts(context, apple, link);
    return;
  }
  final youtube = parseYouTubeLink(link.toString());
  _log.info('Opening $link as ${youtube?.kind.name ?? 'a search'}');
  final navigation = Navigation.of(_window(context));
  if (youtube == null) return navigation.openSearch(query: link.toString(), youtube: false);
  navigation.openYouTube(youtube);
}

/// A link tapped in show notes. An Apple Podcasts show or episode opens
/// here, as does a YouTube video, channel or playlist. Anything else opens
/// in the browser.
Future<void> openWebLink(BuildContext context, Uri url) async {
  if (parseApplePodcastsLink(url.toString()) case final apple?) return openApplePodcasts(context, apple, url);
  final youtube = parseYouTubeLink(url.toString());
  if (youtube == null) {
    await launchUrl(url, mode: LaunchMode.externalApplication);
    return;
  }
  _log.info('Opening $url from show notes as a ${youtube.kind.name}');
  Navigation.of(_window(context)).openYouTube(youtube);
}

/// The window, for what opens in it, under Now Playing or an episode sheet:
/// those close first, and the root's context carries on.
BuildContext _window(BuildContext context) {
  final root = Navigator.of(context, rootNavigator: true);
  root.popUntil((r) => r.isFirst);
  return root.context;
}

/// Opens the page of the channel the YouTube video [episode] is from.
Future<void> openChannelOf(BuildContext context, PodcastEpisode episode) {
  final podcasts = Services.of(context).podcasts;
  return _openChannel(context, episode.channelId, (token) => podcasts.channelOf(episode, token));
}

/// Opens the page of the channel whose YouTube playlist, or video, [show] is.
Future<void> openChannelOfShow(BuildContext context, Podcast show) {
  final podcasts = Services.of(context).podcasts;
  return _openChannel(context, show.channelId, (token) => podcasts.channelOfShow(show, token));
}

/// The channel [id]'s page; which channel, YouTube is [ask]ed when that isn't
/// known.
Future<void> _openChannel(BuildContext context, String? id, Future<YouTubeLink> Function(CancellationToken token) ask) async {
  final here = _window(context);
  final navigation = Navigation.of(here);
  if (id != null) return navigation.openYouTube(channelLink(id));
  tell(here, 'Opening the channel…');
  try {
    final link = await ask(TimeoutCancellationToken(const Duration(seconds: 30)));
    if (here.mounted) ScaffoldMessenger.maybeOf(here)?.hideCurrentSnackBar();
    navigation.openYouTube(link);
  } catch (e, stack) {
    _log.warning('Couldn’t open a channel', e, stack);
    if (here.mounted) tell(here, e is CancelledException ? 'YouTube took too long to answer' : 'Couldn’t open the channel: $e');
  }
}

/// Opens the show an Apple Podcasts [link] names, and over it the episode
/// when the link names one; closes Now Playing or an episode sheet first,
/// as the show opens under them. Apple shares no feed for the shows it
/// hosts itself: those open at [url], in the browser.
Future<void> openApplePodcasts(BuildContext context, ApplePodcastsLink link, Uri url, {bool follow = false}) async {
  final s = Services.of(context);
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  _log.info('Opening $url as Apple Podcasts show ${link.showId}, episode ${link.episodeId}');
  await _guard(context, () async {
    tell(context, 'Opening it…');
    final token = CancellationToken().merge(TimeoutCancellationToken(const Duration(minutes: 1)));
    final found = await s.directory.applePodcast(link, token);
    if (found == null) {
      if (context.mounted) tell(context, 'Apple doesn’t share this show’s feed, so it opens in the browser.');
      await launchUrl(url, mode: LaunchMode.externalApplication);
      return;
    }
    final show = await s.podcasts.open(Uri.parse(found.feedUrl), token, follow: follow);
    final episode = switch (found.episodeGuid) {
      final guid? => s.library.episodes(show.id).where((e) => e.guid == guid).firstOrNull,
      null => null,
    };
    if (!root.mounted) return;
    ScaffoldMessenger.maybeOf(root.context)?.hideCurrentSnackBar();
    root.popUntil((r) => r.isFirst);
    navigation.openShow(show.id);
    if (episode != null) {
      // Over the show page, once it's pushed.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (root.mounted) unawaited(showEpisode(root.context, episode));
      });
    } else if (link.episodeId != null) {
      tell(root.context, 'Couldn’t find that episode in “${show.title}”.');
    }
  });
}

/// Follows the YouTube playlist or channel [link], called [what], with a
/// plan: its videos list here and stream from YouTube at once. On a plan
/// with Listenjar Cloud this device then uploads them too, and it becomes a
/// podcast for any podcast app (cloud_shows.dart). Its page opens unless
/// it's the one the listener is [onPage].
Future<void> followYouTube(BuildContext context, YouTubeLink link, String what, {SearchResult? found, bool onPage = false}) async {
  if (!await mayFollowInCloud(context, what) || !context.mounted) return;
  final s = Services.of(context);
  final navigation = Navigation.of(context);
  await _guard(context, () async {
    final show = await s.podcasts.followYouTube(link, TimeoutCancellationToken(const Duration(minutes: 1)), found: found);
    if (!onPage) navigation.openShow(show.id);
    if (context.mounted) tell(context, 'Following “${show.title}”.');
  });
}

/// Follows [show], looked at so far: any podcast, or with a plan a YouTube
/// playlist or channel.
Future<void> followShow(BuildContext context, Podcast show) async {
  final s = Services.of(context);
  if (show.kind != PodcastKind.youtubeFeed) return s.podcasts.followShow(show);
  await followYouTube(context, parseYouTubeLink(show.feedUrl)!, '“${show.title}”', onPage: true);
}

/// Whether the listener's plan has Listenjar Cloud (Cloud 10 GB, 100 GB). On
/// Local YouTube it doesn't: offers the plans that have it, under [title]. Signed
/// out or free, callers have asked [mayFollowInCloud] and the like first.
Future<bool> mayUseCloud(BuildContext context, String title) async {
  final user = Services.of(context).account.user;
  if (hasCloud(user)) return true;
  await showPlans(context, title: title, cloud: true);
  return false;
}

/// Whether the listener may follow [what] (“Lex Fridman”, this YouTube
/// channel), on this device or in Listenjar Cloud: both take a plan. If they
/// can't, says why: signed out, offers to sign in; on the free plan, the
/// plans.
Future<bool> mayFollowInCloud(BuildContext context, String what) async {
  final user = Services.of(context).account.user;
  if (user == null) {
    await _askToSignIn(
      context,
      title: 'Follow $what',
      body: 'You can play its episodes for free, one at a time. Following a playlist or a channel takes a plan: '
        'with Local YouTube, its new videos stream here from YouTube; with Cloud, '
        'they also become a feed for any podcast app. Sign in to pick a plan.',
    );
    return false;
  }
  if (!isPaid(user)) {
    await showPlans(context, title: 'Follow playlists and channels');
    return false;
  }
  return true;
}

/// Whether the listener may make a podcast of their own. If they can't,
/// says why, as [mayFollowInCloud] does.
Future<bool> mayMakePodcast(BuildContext context) async {
  final user = Services.of(context).account.user;
  if (user == null) {
    await _askToSignIn(
      context,
      title: 'Make a podcast of your own',
      body: 'Gather any YouTube videos into a podcast with your own name and artwork: '
        'on this device with Local YouTube, or as a feed for any podcast app with Cloud. '
        'That takes an account and a plan.',
    );
    return false;
  }
  if (!isPaid(user)) {
    await showPlans(context, title: 'Podcasts of your own');
    return false;
  }
  return true;
}

/// A podcast of the listener's own: on this device, where its videos
/// stream from YouTube, or in Listenjar Cloud, which uploads them for any
/// podcast app. Where the videos they pick can go.
/// A podcast of the listener's own: a show in the library, or, made on a
/// plan with Listenjar Cloud, a feed Listenjar hosts. Which one is the
/// plan's business; it lists, opens and fills the same either way.
final class OwnPodcast {
  const OwnPodcast.show(Podcast this.show) : feed = null;
  const OwnPodcast.feed(Feed this.feed) : show = null;
  final Podcast? show;
  final Feed? feed;

  /// Listenjar hosts it already: adding to it takes a plan with the Cloud.
  bool get hosted => feed != null || show!.isHostedOwn;
  String get title => feed?.title ?? show!.title;
}

/// The listener's podcasts of their own: those here, then those Listenjar
/// hosts that aren't one of them on its way up. Without the listener's feeds
/// (signed out, offline since the start, or still loading) the hosted ones
/// are known by their shows, which the library keeps.
List<OwnPodcast> ownPodcasts(BuildContext context) {
  final s = Services.of(context);
  final here = [for (final p in s.library.podcasts) if (p.isOwn) p];
  final linked = {for (final p in here) ?p.cloudFeedId};
  final feeds = {for (final f in s.feeds.feeds) f.id};
  return [
    for (final p in here) OwnPodcast.show(p),
    for (final f in s.feeds.own) if (!linked.contains(f.id)) OwnPodcast.feed(f),
    for (final p in s.library.podcasts) if (p.isHostedOwn && !feeds.contains(p.cloudFeedId)) OwnPodcast.show(p),
  ];
}

/// Makes a podcast of the listener's own, asking its name, offered as
/// [name]. It starts here; on a plan with Listenjar Cloud it becomes a
/// feed Listenjar hosts too (cloud_shows.dart). Null when they cancel or
/// it fails, which it says.
Future<OwnPodcast?> newOwnPodcast(BuildContext context, {String? name}) async {
  if (!await mayMakePodcast(context) || !context.mounted) return null;
  final title = await askNewPodcast(context, name: name);
  if (title == null || !context.mounted) return null;
  return OwnPodcast.show(Services.of(context).library.createOwn(title));
}

/// The podcast of the listener's own called [title] isn't here to add to:
/// signed out, offers to sign in; signed in, its feed is still on its way.
Future<void> explainNoOwnPodcast(BuildContext context, String title) async {
  if (Services.of(context).account.user != null) return tell(context, 'Still loading “$title”. Try again in a moment.');
  await _askToSignIn(
    context,
    title: 'Sign in to add to “$title”',
    body: 'It’s one of your Listenjar feeds, so adding to it takes the account it’s in.',
  );
}

/// Adds the YouTube video at [url] to [own], a podcast of the listener's
/// own, or, when [own] is null, to a new one they make; returns where it
/// went, or null when it didn't, which it says. [title] and [duration],
/// when search knows them, save looking the video up.
Future<OwnPodcast?> addVideoToOwnPodcast(BuildContext context, String url, OwnPodcast? own, {String? title, Duration? duration}) async {
  final link = parseYouTubeLink(url);
  if (link == null || link.kind != SourceKind.video) return null;
  if (own != null && own.hosted && Services.of(context).account.user == null) {
    await explainNoOwnPodcast(context, own.title);
    return null;
  }
  if (own != null && !await mayMakePodcast(context)) return null;
  if (!context.mounted) return null;
  final target = own ?? await newOwnPodcast(context, name: title);
  if (target == null || !context.mounted) return null;
  // One of theirs in the Cloud from when the plan had it.
  if (target.hosted && !await mayUseCloud(context, 'Add to “${target.title}”')) return null;
  if (!context.mounted) return null;
  final s = Services.of(context);
  final token = TimeoutCancellationToken(const Duration(minutes: 2));
  var added = false;
  await _guard(context, () async {
    // Here first, streaming at once; then in its Listenjar feed, if it has
    // one, which uploads it.
    final feed = target.feed ?? s.feeds.feeds.where((f) => f.id == target.show!.cloudFeedId).firstOrNull;
    final show = target.show ?? s.library.podcasts.where((p) => p.cloudFeedId == feed!.id).firstOrNull;
    final episode = show == null ? null : await s.podcasts.addToOwn(show, link, token, title: title, duration: duration);
    // One episode per video: one it has already, it has in its feed too.
    final there = show != null && episode == null;
    if (feed != null && !there) await s.feeds.addVideo(feed, link.url, token);
    if (context.mounted) {
      tell(context, there ? 'It’s already in “${target.title}”.' : 'Added to “${target.title}”.');
    }
    added = true;
  });
  return added ? target : null;
}

Future<void> _guard(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } on PlanLimit {
    if (context.mounted) await showPlans(context, title: 'Your storage is full', cloud: true);
  } catch (e, stack) {
    _log.warning('Couldn’t add a shared link', e, stack);
    if (context.mounted) tell(context, 'Couldn’t add that: $e');
  }
}

/// Offers to sign in; yes closes Now Playing, if it's open, for Settings,
/// whose account panel has the ways to sign in.
Future<void> _askToSignIn(BuildContext context, {required String title, required String body}) async {
  final text = Theme.of(context).textTheme;
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: brand.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
      title: Text(title, style: text.titleLarge),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Text(
          body,
          style: text.bodyMedium!.copyWith(color: brand.fgSoft),
        ),
      ),
      actions: [
        TextButton(style: brand.button(brand.Tone.quiet, brand.ButtonSize.sm), onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
        TextButton(style: brand.button(brand.Tone.accent, brand.ButtonSize.sm), onPressed: () => Navigator.pop(context, true), child: const Text('Sign in')),
      ],
    ),
  );
  if (go != true || !context.mounted) return;
  root.popUntil((route) => route.isFirst);
  navigation.openSettings();
}
