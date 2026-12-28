// The app's addresses (links.dart) for what it shows: each show's and
// episode's, for Share… and, in a browser, the address bar.
//
// In a browser Flutter's Router keeps the address bar and the browser's
// history, with path addresses (usePathUrlStrategy in main.dart): the shell
// (shell.dart) tells [AddressRouter] the address of the page in front, and
// the Router hands it what the browser asks for, at the start and on Back
// and Forward, for the shell to open.
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show FeedVisibility, SourceKind;
import 'library.dart' show Podcast, PodcastEpisode, PodcastKind;
import 'links.dart';
import 'settings_page.dart' show SettingsPane, SettingsPanePage;
import 'show_page.dart' show ShowPage;
import 'sign_in_screens.dart' show SignInEmailPage;
import 'ui.dart' show Services;

/// The address of [show], on the tab of a channel's page [tab] if one, at
/// its [episode] (a guid) and [startAt] timestamp if given; null for a custom
/// podcast on this device that isn't synced yet.
String? showAddress(Podcast show, {ChannelTab? tab, String? episode, Duration? startAt}) {
  if (show.tabOf case (final channel, final listed)) return youtubeAddress(channelLink(channel, tab: listed), startAt: startAt);
  if (show.source case final source?) {
    return youtubeAddress(tab == null ? source : YouTubeLink(source.kind, source.id, source.url, tab: tab), startAt: startAt);
  }
  if (show.isOwn && show.cloudFeedId != null) return hostedAddress(show.cloudFeedId!, show.title, episode: episode, startAt: startAt);
  // Someone else's podcast on Listenjar, at its page's address.
  if (hostedFeedId(show.feedUrl) case final id?) return hostedAddress(id, show.title, episode: episode, startAt: startAt);
  if (show.feedUrl.startsWith('listenjar:public/')) {
    return hostedAddress(show.feedUrl.substring('listenjar:public/'.length), show.title, episode: episode, startAt: startAt);
  }
  if (show.kind == PodcastKind.rss) return feedAddress(show.feedUrl, episode: episode, startAt: startAt);
  return null;
}

/// The address of [episode], of [show], optionally at [startAt]: a YouTube
/// video's own, any other at its show's. A video's may name a [quote] in
/// its caption [track] and the [list] it is shared from (links.dart).
String? episodeAddress(
  PodcastEpisode episode,
  Podcast? show, {
  Duration? startAt,
  QuoteSpan? quote,
  String? track,
  String? list,
}) {
  if (show == null) return null;
  if (episode.videoId case final video? when show.fromYouTube) {
    return youtubeAddress(
      YouTubeLink(SourceKind.video, video, youTubeVideoUrl(video)),
      startAt: startAt,
      quote: quote,
      track: track,
      list: list,
    );
  }
  return showAddress(show, episode: episode.guid, startAt: quote?.from ?? startAt);
}

/// The playlist or channel a video of [show] is shared from, for its page
/// to list beside it: the playlist the show is, else the channel.
String? sharedList(Podcast show, PodcastEpisode episode) {
  if (show.tabOf case (final channel, _)) return channel;
  return switch (show.source) {
    YouTubeLink(kind: SourceKind.playlist, :final id) => id,
    YouTubeLink(kind: SourceKind.channel, :final id) when id.startsWith('UC') => id,
    _ => show.channelId ?? episode.channelId,
  };
}

/// [show]'s address for others to open (on listenjar.com): none for a custom
/// podcast while its page is private, as its feed is private till then.
String? sharedShowAddress(BuildContext context, Podcast show, {ChannelTab? tab}) =>
  _shared(context, show) ? showAddress(show, tab: tab) : null;

/// [episode]'s, of [show], for others to open, optionally at [startAt] or
/// a [quote] in caption [track]: a YouTube video's is YouTube's, anyone's,
/// with the list it was played from ([sharedList]).
String? sharedEpisodeAddress(
  BuildContext context,
  PodcastEpisode episode,
  Podcast? show, {
  Duration? startAt,
  QuoteSpan? quote,
  String? track,
}) => switch (show) {
  final show? when show.fromYouTube && episode.videoId != null || _shared(context, show) => episodeAddress(
    episode,
    show,
    startAt: startAt,
    quote: quote,
    track: track,
    list: show.fromYouTube ? sharedList(show, episode) : null,
  ),
  _ => null,
};

bool _shared(BuildContext context, Podcast show) =>
  !show.isOwn ||
  Services.of(context).feeds.own.any((f) => f.id == show.cloudFeedId && f.visibility == FeedVisibility.public);

/// The address of [page], one the shell shows; null for a page with none of
/// its own, which is at its section's.
String? pageAddress(BuildContext context, Widget page) {
  final s = Services.of(context);
  return switch (page) {
    ShowPage(:final podcastId?, :final tab) => switch (s.library.podcast(podcastId)) {
      final show? => showAddress(show, tab: tab),
      null => null,
    },
    ShowPage(:final feedId?) => switch (s.feeds.feeds.where((f) => f.id == feedId).firstOrNull) {
      final feed? => hostedAddress(feed.id, feed.title),
      null => null,
    },
    ShowPage(:final link?) => youtubeAddress(link),
    SettingsPanePage(:final pane) => pane.path,
    // Over the account's: a browser's Back returns to it.
    SignInEmailPage(:final forgot) => '${SettingsPane.account.path}/${forgot ? 'password' : 'email'}',
    _ => null,
  };
}

/// The address the Router keeps: the path and query, but for `?url=`, a
/// link shared to the app (shared_links.dart), which isn't where it is.
final class AddressParser extends RouteInformationParser<String> {
  const AddressParser();

  @override
  Future<String> parseRouteInformation(RouteInformation routeInformation) {
    final uri = routeInformation.uri;
    final query = {...uri.queryParameters}..remove('url');
    return SynchronousFuture([
      if (uri.path.isEmpty) '/' else uri.path,
      if (query.isNotEmpty) '?${Uri(queryParameters: query).query}',
    ].join());
  }

  @override
  RouteInformation restoreRouteInformation(String configuration) => RouteInformation(uri: Uri.parse(configuration));
}

/// The app in a browser under the Router: [home] on the one navigator that
/// dialogs open on, as MaterialApp's own would be, and the address of the
/// page in front.
final class AddressRouter extends RouterDelegate<String> with ChangeNotifier, PopNavigatorRouterDelegateMixin<String> {
  AddressRouter(this.home);
  final Widget home;

  @override
  final navigatorKey = GlobalKey<NavigatorState>();

  late final _page = MaterialPage<void>(child: home);

  String _address = '/';

  /// Opens what the browser asks for; until the shell is there, the address
  /// waits in [pending].
  void Function(String address)? onBrowse;
  String? pending;

  @override
  String get currentConfiguration => _address;

  /// The page in front is at [address] now: a new entry in the browser's
  /// history, unless it is where the browser is already.
  void show(String address) {
    if (address == _address) return;
    _address = address;
    notifyListeners();
  }

  @override
  Future<void> setNewRoutePath(String configuration) {
    if (configuration != _address) {
      // Where the browser is now, so the bar keeps it while it opens.
      _address = configuration;
      if (onBrowse case final browse?) {
        browse(configuration);
      } else {
        pending = configuration;
      }
    }
    return SynchronousFuture(null);
  }

  @override
  Widget build(BuildContext context) => Navigator(
    key: navigatorKey,
    pages: [_page],
    onDidRemovePage: (_) {},
  );
}
