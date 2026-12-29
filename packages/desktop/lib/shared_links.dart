// Links shared to Listenjar from other apps, and what it does with them.
//
// Each platform's runner holds them until Dart takes them: Android's share
// sheet and links opened with the app wait in SharedLinks.java, which Dart
// calls over JNI; a `<scheme>://open?url=…` link waits in SharedLinks.swift
// on iOS, over FFI, and in macOS's runner, on the `listenjar/links` channel.
// Linux and Windows pass a link as an argument: a first launch's to main(),
// a second launch's on that channel. In a browser the page's address carries
// it, as `?url=…`. Besides `<scheme>://open?url=…`, the scheme opens the app's
// own addresses (links.dart), listenjar://podcasts/youtube/video/… say, as the
// web app opens them at app.listenjar.com.
//
// A YouTube video, channel or playlist opens, for anyone to look at and play
// from; following a channel or playlist there takes a paid plan, and so does
// adding a video to a podcast of the listener's own. Any other link goes to
// search, which knows podcast feeds. Local YouTube pays for everything on
// this device; an RSS feed takes RSS 10 GB or 100 GB
// (mayUseCloud). An Apple Podcasts link opens its show, and the episode it
// names, through Apple's directory. Links in show notes open here too
// (openWebLink), or in the browser, and so does the channel a video or a
// playlist is from (openChannelOf, openChannelOfShow). listenjar.com/pricing
// opens the plans, on the plan and billing its `price` names if it does
// (listenjar_10gb_yearly), and a link to the app's own address (links.dart) opens
// what it names (openAppAddress). A link that is none of those, t.co's or
// bit.ly's say, is followed to where it leads first (_destination), and that
// opens by the same rules: a t.co link to a YouTube video opens the video.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpClient, HttpHeaders, HttpStatus;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'backend/api.dart' show Feed, SourceKind;
import 'library.dart' show Podcast, PodcastEpisode, PodcastKind;
import 'config.dart' show appScheme, currentConfig;
import 'feeds.dart' show Feeds;
import 'follow_note.dart';
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'net.dart' as net;
import 'os.dart';
import 'plans.dart' show PlansFrom, askNewPodcast, hasCloud, isPaid, showPlans;
import 'rss.dart' show userAgent;
import 'settings_page.dart' show SettingsPane;
import 'shared_links_native.dart' if (dart.library.js_interop) 'shared_links_web.dart';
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
    if (kIsWeb) {
      takePageLink(_take);
    } else if (Platform.isAndroid) {
      listenAndroidLinks(_take);
    } else if (Platform.isIOS) {
      listenIOSLinks(_take);
    } else {
      _listenChannel();
    }
  }

  static const _channel = MethodChannel('listenjar/links');
  Uri? _waiting;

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

/// The link in [text]: a web link, a `<scheme>://open?url=…` wrapper, one of
/// the app's addresses at the scheme, or the first link in shared text
/// ("Watch this: https://youtu.be/…").
Uri? linkIn(String text) {
  final match = RegExp(r'[a-z][a-z0-9+.-]*://\S*', caseSensitive: false).firstMatch(text);
  if (match == null) return null;
  final uri = Uri.tryParse(match[0]!);
  if (uri == null) return null;
  if (uri.scheme == appScheme) {
    if (uri.host == 'open') {
      return switch (uri.queryParameters['url']) {
        final inner? => linkIn(inner),
        null => null,
      };
    }
    // Sign-in and Checkout bring the window back; signin.dart and plans.dart
    // handle the rest.
    return parseAppLink(uri.toString()) == null ? null : uri;
  }
  return uri.scheme == 'http' || uri.scheme == 'https' ? uri : null;
}

/// Whether [link] is the website's pricing page.
bool _isPricing(Uri link) =>
  link.path == '/pricing' && {'listenjar.com', 'www.listenjar.com', currentConfig().web.host}.contains(link.host);

/// Whether [link] is one the rules at the top of this file name, so it
/// opens as it is: anything else goes to search.
bool _knows(Uri link) =>
  _isPricing(link) ||
  parseAppLink('$link') != null ||
  parseApplePodcastsLink('$link') != null ||
  parseYouTubeLink('$link') != null;

/// Opens [link], as the rules at the top of this file say.
Future<void> openLink(BuildContext context, Uri link) async {
  if (!_knows(link)) {
    link = await _following(context, link);
    if (!context.mounted) return;
  }
  if (_isPricing(link)) {
    await showPlans(context, from: PlansFrom.pricingPage, price: link.queryParameters['price']);
    return;
  }
  if (parseAppLink(link.toString()) case final address?) return openAppAddress(_window(context), address);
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

/// Where [link] leads (_destination), saying it's being opened when finding
/// out takes a moment.
Future<Uri> _following(BuildContext context, Uri link) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  var told = false;
  final slow = Timer(const Duration(milliseconds: 500), () {
    if (!context.mounted) return;
    tell(context, 'Opening it…');
    told = true;
  });
  try {
    return await _destination(link, TimeoutCancellationToken(const Duration(seconds: 30)));
  } finally {
    slow.cancel();
    if (told) messenger?.hideCurrentSnackBar();
  }
}

final _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);

/// Where [link] leads: the redirects it answers with followed, and a page
/// that sends a browser on with a refresh (t.co's answer to one), until a
/// link the app knows (_knows), one that leads nowhere else, or the tenth.
/// One that doesn't answer ends it at the last that did.
Future<Uri> _destination(Uri link, CancellationToken token) async {
  final seen = {link};
  var at = link;
  try {
    while (!_knows(at) && seen.length <= 10) {
      final next = await _onFrom(at, token);
      if (next == null || !next.isScheme('http') && !next.isScheme('https') || !seen.add(next)) break;
      at = next;
    }
  } catch (e) {
    _log.info('Couldn’t follow $at', e);
  }
  if (at != link) _log.info('$link leads to $at');
  return at;
}

/// Where [url] sends whoever asks for it on to, if anywhere.
Future<Uri?> _onFrom(Uri url, CancellationToken token) async {
  // Not a browser's name: t.co, for one, then redirects instead of answering
  // with a page.
  final response = await net.get(_http, url, const {HttpHeaders.userAgentHeader: userAgent}, token, followRedirects: false);
  final body = net.audible(_http, response);
  final location = response.headers.value(HttpHeaders.locationHeader);
  if (response.isRedirect && location != null) {
    await body.listen(null).cancel();
    return url.resolve(location);
  }
  if (response.statusCode != HttpStatus.ok || response.headers.contentType?.mimeType != 'text/html') {
    await body.listen(null).cancel();
    return null;
  }
  // A refresh is in the page's head.
  final head = <int>[];
  await for (final chunk in body) {
    head.addAll(chunk);
    if (head.length >= 16 * 1024) break;
  }
  return _refresh(url, utf8.decode(head, allowMalformed: true));
}

final _meta = RegExp(r'<meta\b[^>]*>', caseSensitive: false);
final _isRefresh = RegExp(r'''http-equiv\s*=\s*["']?refresh\b''', caseSensitive: false);
final _refreshTo = RegExp(r'''content\s*=\s*["']?\s*\d[^;,"']*[;,]\s*url\s*=\s*["']?([^"'>\s]+)''', caseSensitive: false);

/// Where [page]'s `<meta http-equiv="refresh" content="0;URL=…">`, in its
/// [html], sends a browser on to.
Uri? _refresh(Uri page, String html) {
  for (final tag in _meta.allMatches(html)) {
    if (!_isRefresh.hasMatch(tag[0]!)) continue;
    final to = _refreshTo.firstMatch(tag[0]!)?[1];
    final url = to == null ? null : Uri.tryParse(to.replaceAll('&amp;', '&'));
    if (url != null) return page.resolveUri(url);
  }
  return null;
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

/// Opens [podcastId]'s page, closing Now Playing or an episode sheet first.
void openShowPage(BuildContext context, int podcastId) => Navigation.of(_window(context)).openShow(podcastId);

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
    if (here.mounted) {
      tell(here, e is CancelledException ? 'YouTube took too long to answer' : 'Couldn’t open the channel: $e', error: e, youtube: true);
    }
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
      if (context.mounted) tell(context, 'Apple doesn’t share this show’s RSS feed, so it opens in the browser.');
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
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!root.mounted) return;
        await showEpisode(root.context, episode);
        // The episode lies over any note.
        if (follow && root.mounted) tellFollowed(root.context, show);
      });
      return;
    }
    final missing = link.episodeId != null;
    if (missing) tell(root.context, 'Couldn’t find that episode in “${show.title}”.');
    if (follow) tellFollowed(root.context, show, after: missing);
  });
}

/// Opens [address], one of the app's own (links.dart): a section, a YouTube
/// page, or a podcast's, with the episode it names in its sheet over it. A
/// podcast of the listener's own on Listenjar opens as theirs; any other is
/// looked at, as a link to its feed would open it.
Future<void> openAppAddress(BuildContext context, AppAddress address) async {
  if (openAppAddressNow(context, address)) return;
  final PodcastAddress(:feed, :hostedId, :episode, :startAt) = address as PodcastAddress;
  final s = Services.of(context);
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  _log.info('Opening $feed${episode == null ? '' : ', episode $episode'}');
  await _guard(context, () async {
    tell(context, 'Opening it…');
    final token = CancellationToken().merge(TimeoutCancellationToken(const Duration(minutes: 1)));
    final show = hostedId != null
      ? await s.podcasts.openHosted(hostedId, feed, token)
      : await s.podcasts.open(feed, token);
    if (!root.mounted) return;
    ScaffoldMessenger.maybeOf(root.context)?.hideCurrentSnackBar();
    navigation.openShow(show.id);
    openEpisodeOver(root, show, episode, startAt: startAt);
  });
}

/// Opens [address] at once, as [openAppAddress] would, when nothing has to
/// come first: anything but a podcast this device doesn't have yet, whose
/// feed does (false). Before the window's first frame too, so that frame is
/// already the address's page (shell.dart).
bool openAppAddressNow(BuildContext context, AppAddress address) {
  final s = Services.of(context);
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  switch (address) {
    case SectionAddress(:final path):
      navigation.openSection(path);
    case YouTubeAddress(:final link, :final startAt):
      navigation.openYouTube(link, startAt: startAt);
    case PodcastAddress(:final hostedId?, :final episode, :final startAt) when s.feeds.feeds.any((f) => f.id == hostedId):
      switch (s.library.ownByFeed(hostedId)) {
        case final show?:
          navigation.openShow(show.id);
          openEpisodeOver(root, show, episode, startAt: startAt);
        case null:
          navigation.openFeed(hostedId);
      }
    case PodcastAddress(:final feed, :final hostedId, :final episode, :final startAt):
      final show = s.library.podcastByUrl(feed.toString()) ??
        (hostedId == null ? null : s.library.podcastByUrl('listenjar:public/$hostedId'));
      if (show == null) return false;
      navigation.openShow(show.id);
      openEpisodeOver(root, show, episode, startAt: startAt);
  }
  return true;
}

/// [show]'s episode [guid], if one, in its sheet over the show's page once
/// that's pushed. If [startAt] is given, seeks/starts playback at that moment.
void openEpisodeOver(NavigatorState root, Podcast show, String? guid, {Duration? startAt}) {
  if (guid == null && startAt == null) return;
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!root.mounted) return;
    final s = Services.of(root.context);
    final episodes = s.library.episodes(show.id);
    final episode = guid != null
      ? episodes.where((e) => e.guid == guid).firstOrNull
      : episodes.firstOrNull;
    if (episode != null) {
      if (guid != null) unawaited(showEpisode(root.context, episode));
      if (startAt != null && startAt > Duration.zero && episode.live == null) {
        unawaited(s.player.playEpisode(episode, startAt: startAt));
      }
    } else if (guid != null) {
      tell(root.context, 'Couldn’t find that episode in “${show.title}”.');
    }
  });
}

/// Follows the YouTube playlist or channel [link], called [what], with a
/// plan: its videos list here and stream from YouTube at once, on every
/// device. [inCloud], it goes in the listener's Cloud too: its audio is
/// uploaded, with a feed for any podcast app (cloud_shows.dart). Its page
/// opens unless it's the one the listener is [onPage].
Future<void> followYouTube(
  BuildContext context,
  YouTubeLink link,
  String what, {
  SearchResult? found,
  bool onPage = false,
  bool inCloud = false,
}) async {
  if (!await mayFollowInCloud(context, what) || !context.mounted) return;
  if (inCloud && (!await mayUseCloud(context, 'Follow $what with its RSS feed') || !context.mounted)) return;
  final s = Services.of(context);
  final navigation = Navigation.of(context);
  await _guard(context, () async {
    final token = TimeoutCancellationToken(const Duration(minutes: 1));
    final show = await s.podcasts.followYouTube(link, token, found: found);
    if (!onPage) navigation.openShow(show.id);
    if (inCloud) await s.feeds.add(show.feedUrl, token);
    if (!context.mounted) return;
    if (inCloud) return tell(context, 'Following “${show.title}”, with its RSS feed. Tap RSS for the link.');
    tellFollowed(context, show);
  }, youtube: true);
}

/// Follows [show], looked at so far: any podcast, or with a plan a YouTube
/// playlist or channel, [inCloud] or not.
Future<void> followShow(BuildContext context, Podcast show, {bool inCloud = false}) async {
  final s = Services.of(context);
  if (show.kind != PodcastKind.youtubeFeed) {
    s.podcasts.followShow(show);
    return tellFollowed(context, show);
  }
  await followYouTube(context, parseYouTubeLink(show.feedUrl)!, '“${show.title}”', onPage: true, inCloud: inCloud);
}

/// What following a YouTube playlist or channel offers on an RSS plan:
/// following it with its RSS feed first, or following it in Listenjar only.
/// Each says what it gives: only the first makes an audio-only RSS feed for
/// another podcast app.
List<Widget> followChoices(void Function({required bool inCloud}) follow) => [
  MenuEntry('Follow with RSS feed', icon: Glyphs.feed, detail: 'Also an audio-only RSS feed for podcast apps', onPressed: () => follow(inCloud: true)),
  MenuEntry('Follow', icon: Glyphs.plus, detail: 'Plays in Listenjar only, on all your devices', onPressed: () => follow(inCloud: false)),
];

/// Puts [show], followed, in the listener's Cloud, on a plan that has it.
/// Throws [PlanLimit] when their storage is full.
Future<void> getRssFeed(Feeds feeds, Podcast show, Feed? feed) async {
  if (show.isOwn) {
    if (feed == null) throw StateError('“${show.title}” is still on its way to your account. Try again in a moment.');
    await feeds.putInCloud(feed);
  } else {
    await feeds.add(show.feedUrl, TimeoutCancellationToken(const Duration(minutes: 1)));
  }
}

/// Whether the listener's plan has Listenjar RSS (RSS 10 GB, 100 GB). On
/// Local YouTube it doesn't: offers the plans that have it, under [title]. Signed
/// out or free, callers have asked [mayFollowInCloud] and the like first.
Future<bool> mayUseCloud(BuildContext context, String title) async {
  final user = Services.of(context).account.user;
  if (hasCloud(user)) return true;
  await showPlans(context, from: PlansFrom.rssFeed, title: title, cloud: true);
  return false;
}

/// Whether the listener may follow [what] (“Lex Fridman”, this YouTube
/// channel), in Listenjar or with an RSS feed: both take a plan. If they
/// can't, says why: signed out, offers to sign in; on the free plan, the
/// plans, where a free week lets them go on.
Future<bool> mayFollowInCloud(BuildContext context, String what) async {
  final user = Services.of(context).account.user;
  if (user == null) {
    await _askToSignIn(
      context,
      title: 'Follow $what',
      body: 'You can play its episodes for free, one at a time. Following a playlist or a channel takes a plan: '
        'with Local YouTube, its new videos stream from YouTube on all your devices; with Listenjar RSS, '
        'you can also keep their audio, with an audio-only RSS feed for any podcast app. Sign in to pick a plan.',
    );
    return false;
  }
  if (!isPaid(user)) {
    return showPlans(context, from: PlansFrom.follow, title: 'Follow playlists and channels', next: 'Follow $what');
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
        'on this device with Local YouTube, or as an audio-only RSS feed for any podcast app with Listenjar RSS. '
        'That takes an account and a plan.',
    );
    return false;
  }
  if (!isPaid(user)) {
    return showPlans(context, from: PlansFrom.ownPodcast, title: 'Podcasts of your own', next: 'Make your podcast');
  }
  return true;
}

/// A podcast of the listener's own: a show in the library, or, made on
/// another device, a feed that is one here a moment later
/// (cloud_shows.dart). It lists, opens and fills the same either way.
final class OwnPodcast {
  const OwnPodcast.show(Podcast this.show) : feed = null;
  const OwnPodcast.feed(Feed this.feed) : show = null;
  final Podcast? show;
  final Feed? feed;

  String get title => feed?.title ?? show!.title;
}

/// The listener's podcasts of their own: those here, then those made on
/// another device that aren't here yet.
List<OwnPodcast> ownPodcasts(BuildContext context) {
  final s = Services.of(context);
  final here = [for (final p in s.library.podcasts) if (p.isOwn) p];
  final linked = {for (final p in here) ?p.cloudFeedId};
  return [
    for (final p in here) OwnPodcast.show(p),
    for (final f in s.feeds.own) if (!linked.contains(f.id)) OwnPodcast.feed(f),
  ];
}

/// Makes a custom podcast of the listener's own, asking its name (offered as
/// [name]) and, on Cloud, whether it goes in their Cloud at once. Synced to
/// Listenjar on all paid plans (Local YouTube stores metadata & artwork only,
/// never audio in the media bucket). Null when cancelled or failed.
Future<Podcast?> newOwnPodcast(BuildContext context, {String? name}) async {
  if (!await mayMakePodcast(context) || !context.mounted) return null;
  final s = Services.of(context);
  final cloud = hasCloud(s.account.user);
  final asked = await askNewPodcast(context, name: name, cloud: cloud);
  if (asked == null || !context.mounted) return null;
  Podcast? made;
  await _guard(context, () async {
    final feed = await s.feeds.create(asked.title, inCloud: cloud && asked.inCloud);
    made = s.library.ownByFeed(feed.id) ?? s.library.createOwn(asked.title, cloudFeedId: feed.id);
  });
  return made;
}

/// The podcast of the listener's own called [title] isn't here to add to
/// yet: its feed is still on its way.
void explainNoOwnPodcast(BuildContext context, String title) =>
  tell(context, 'Still loading “$title”. Try again in a moment.');

/// Adds the YouTube video at [url] to [own], a podcast of the listener's
/// own, or, when [own] is null, to a new one they make; returns where it
/// went, or null when it didn't, which it says. [title] and [duration],
/// when search knows them, save looking the video up.
Future<OwnPodcast?> addVideoToOwnPodcast(BuildContext context, String url, OwnPodcast? own, {String? title, Duration? duration}) async {
  final link = parseYouTubeLink(url);
  if (link == null || link.kind != SourceKind.video) return null;
  if (own != null && Services.of(context).account.user == null) {
    await _askToSignIn(
      context,
      title: 'Sign in to add to “${own.title}”',
      body: 'Adding videos to your podcasts takes the account and the plan they’re in.',
    );
    return null;
  }
  if (own != null && !await mayMakePodcast(context)) return null;
  if (!context.mounted) return null;
  final target = own ?? switch (await newOwnPodcast(context, name: title)) {
    final show? => OwnPodcast.show(show),
    null => null,
  };
  if (target == null || !context.mounted) return null;
  final s = Services.of(context);
  final token = TimeoutCancellationToken(const Duration(minutes: 2));
  var added = false;
  await _guard(context, () async {
    // Here, streaming at once; its Listenjar feed, if it has one, gets it
    // next (cloud_shows.dart), and in the Cloud uploads it.
    final show = target.show ?? switch (target.feed!) {
      final feed => s.library.ownByFeed(feed.id) ?? s.library.createOwn(feed.title, cloudFeedId: feed.id, artworkUrl: feed.imageUrl),
    };
    final episode = await s.podcasts.addToOwn(show, link, token, title: title, duration: duration);
    if (context.mounted) {
      tell(context, episode == null ? 'It’s already in “${target.title}”.' : 'Added to “${target.title}”.');
    }
    added = true;
  }, youtube: true);
  return added ? target : null;
}

Future<void> _guard(BuildContext context, Future<void> Function() action, {bool youtube = false}) async {
  try {
    await action();
  } on PlanLimit {
    if (context.mounted) await showPlans(context, from: PlansFrom.storageFull, title: 'Your storage is full', cloud: true);
  } catch (e, stack) {
    _log.warning('Couldn’t add a shared link', e, stack);
    if (context.mounted) tell(context, 'Couldn’t add that: $e', error: e, youtube: youtube);
  }
}

/// Offers to sign in; yes closes Now Playing, if it's open, for Settings,
/// whose account panel has the ways to sign in.
Future<void> _askToSignIn(BuildContext context, {required String title, required String body}) async {
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  final go = await showDialog<bool>(
    context: context,
    builder: (context) {
      final p = brand.Surface.of(context);
      final text = Theme.of(context).textTheme;
      return AlertDialog(
        backgroundColor: p.sheet,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        title: Text(title, style: text.titleLarge),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Text(
            body,
            style: text.bodyMedium!.copyWith(color: p.fgSoft),
          ),
        ),
        actions: [
          TextButton(style: p.button(brand.Tone.quiet, brand.ButtonSize.sm), onPressed: () => Navigator.pop(context, false), child: const Text('Not now')),
          TextButton(style: p.button(brand.Tone.accent, brand.ButtonSize.sm), onPressed: () => Navigator.pop(context, true), child: const Text('Sign in')),
        ],
      );
    },
  );
  if (go != true || !context.mounted) return;
  root.popUntil((route) => route.isFirst);
  navigation.openSettings(SettingsPane.account);
}
