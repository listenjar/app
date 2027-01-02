// The window: the player's sections. Listenjar RSS has none of its own:
// its feeds are shows in the Library (cloud.dart). Wide windows (desktop, tablets) get a sidebar; phones a bottom bar. The
// mini player sits under every section once something is loaded and opens
// Now Playing (now_playing.dart). Each section keeps one stack of pages, so
// a show opened from search comes back with the search behind it. A show
// picked in the sidebar is a destination of its own, like a section: it
// takes the middle's place rather than going on a stack.
//
// In a browser the address bar says where the window is (addresses.dart):
// the page in front's address, or its section's, and Back and Forward go
// back to a page still on a stack or open it afresh.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior, PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'addresses.dart';
import 'backend/api.dart' show User;
import 'backend_sync.dart' show BackendSync;
import 'card.dart' show settleDownloads;
import 'cloud.dart';
import 'downloads_page.dart';
import 'duo.dart';
import 'feeds.dart' show Feeds;
import 'follow_note.dart' show notesOver;
import 'home_page.dart';
import 'keys.dart';
import 'cloud_shows.dart' show pendingFeeds;
import 'library.dart' show Library, Podcast;
import 'library_page.dart';
import 'links.dart' show PodcastAddress, SectionAddress, YouTubeLink, channelLink, parseAppAddress;
import 'marks.dart';
import 'now_playing.dart';
import 'patches.dart' show checkPatches;
import 'plans.dart';
import 'plans_return.dart' if (dart.library.js_interop) 'plans_return_web.dart';
import 'rss_sheet.dart' show showRssWelcome;
import 'search_page.dart';
import 'settings_page.dart';
import 'show_page.dart';
import 'shared_links.dart';
import 'sleeve.dart' show Glass;
import 'support.dart';
import 'theme.dart' as brand;
import 'ui.dart';

enum Section {
  home('Listen Now', Glyphs.headphones, '/'),
  library('Library', Glyphs.grid, '/library'),
  search('Search', Glyphs.search, '/search'),
  downloads('Downloads', Glyphs.download, '/downloads'),
  settings('Settings', Glyphs.gear, '/settings');

  const Section(this.label, this.icon, this.path);
  final String label;
  final Glyph icon;

  /// Its address (links.dart).
  final String path;
}

/// Phones' bottom bar, Settings last, as in the sidebar. Downloads are a tap
/// away in Library, and Up Next is in the player on every width
/// (now_playing.dart).
const _phoneSections = [Section.home, Section.library, Section.search, Section.settings];

/// From this width the sidebar shows.
const wideWidth = 760.0;

/// Whether the sidebar has every section. An iPhone Duo's has the shows
/// followed alone: its tabs stay where they are as it opens, on the side
/// (duo.dart), and what they lack is where a phone has it.
bool sidebarHasSections(BuildContext context) =>
  MediaQuery.sizeOf(context).width >= wideWidth && DuoWindow.barOf(context) == null;

/// How far macOS's titlebar reaches into the window: the window's content
/// runs under it, its buttons floating over the top left, and an empty
/// unified toolbar makes it 52pt (macos/Runner/MainFlutterWindow.swift).
const _macTitlebar = 52.0;

/// Gives macOS's titlebar to everything under [child] as top padding, the way
/// a phone's status bar is: every page and sheet clears the window buttons as
/// it clears a status bar, and artwork still runs on under them.
Widget windowInsets(BuildContext context, Widget child) {
  if (defaultTargetPlatform != TargetPlatform.macOS) return child;
  final media = MediaQuery.of(context);
  return MediaQuery(
    data: media.copyWith(
      padding: media.padding.copyWith(top: math.max(media.padding.top, _macTitlebar)),
      viewPadding: media.viewPadding.copyWith(top: math.max(media.viewPadding.top, _macTitlebar)),
    ),
    child: child,
  );
}

final class Shell extends StatefulWidget {
  const Shell({super.key, required this.links});

  /// Links shared to the app, which the shell opens as they come.
  final IncomingLinks links;

  @override
  State<Shell> createState() => _ShellState();
}

final class _ShellState extends State<Shell> implements NavigationTarget {
  Section _section = Section.home;

  /// How tall the floating mini player is on a wide window, so pages can
  /// scroll their last rows clear of it.
  double _miniPlayer = 0;

  /// How wide the listener made the sidebar; null until they do. A window
  /// too narrow for it shows less ([_railFit]), and all of it once widened.
  double? _railWidth;

  /// The sidebar's edge is being dragged.
  bool _resizing = false;

  /// Whether there are shows for an iPhone Duo's sidebar; without any, the
  /// page has its room.
  bool _following = false;
  final _navigators = {for (final s in Section.values) s: GlobalKey<NavigatorState>()};

  /// Each section's pages, and the sidebar show's.
  late final _pages = {for (final s in Section.values) s: _Pages(_frontChanged)};

  /// Pages opened before the first frame, over their section's own page as
  /// its stack starts ([_push]).
  final _starting = <Section, List<Widget>>{};
  late var _showPages = _Pages(_frontChanged);

  /// The show the sidebar opened, in front of every section; null while a
  /// section shows.
  int? _sidebarShow;

  /// The sidebar show's own stack, new for each show picked.
  var _showNavigator = GlobalKey<NavigatorState>();

  /// The stack in front.
  NavigatorState? get _front =>
    (_sidebarShow == null ? _navigators[_section]! : _showNavigator).currentState;

  /// What the page in front is, for the sidebar's glass.
  final _showing = Showing();

  final _railScroll = ScrollController();

  /// The sidebar's rows, where they've been built.
  final _railKeys = <_RailRow, GlobalKey>{};

  /// The row the keyboard last walked to, and the page it opened, null until
  /// that has arrived. While that page is in front the walk goes on from
  /// there: a section may come back with a show on top, which takes the pill.
  ({_RailRow row, Route<Object?>? page})? _walked;

  /// Search asked for from elsewhere, for the search page to pick up.
  final search = SearchRequest();

  AppLifecycleState? _lifecycleState;

  late final _lifecycle = AppLifecycleListener(
    onResume: () {
      final s = Services.of(context);
      unawaited(s.podcasts.refreshAll());
      s.feeds.cameToFront();
      s.sync.cameToFront();
      s.analytics.cameToFront();
      checkPatches();
      // An SD card may have gone in or out meanwhile.
      unawaited(settleDownloads(s.library));
    },
    onShow: () => Services.of(context).analytics.cameToFront(),
    onHide: () {
      final s = Services.of(context);
      s.sync.leftFront();
      s.analytics.leftFront();
    },
    onStateChange: (state) {
      final was = _lifecycleState;
      _lifecycleState = state;
      // On Windows the window stays hidden until the first frame; opening unfocused
      // can move detached/hidden -> inactive without firing onShow or onResume.
      if (state == AppLifecycleState.inactive &&
          (was == null || was == AppLifecycleState.detached || was == AppLifecycleState.hidden)) {
        Services.of(context).analytics.cameToFront();
      }
    },
    // A phone's, back from the background.
    onRestart: () {
      final s = Services.of(context);
      s.youtube.wake();
      s.directory.wake();
      unawaited(s.player.wake());
    },
  );

  Navigation? _navigation;
  Library? _library;
  Feeds? _feeds;
  BackendSync? _sync;

  /// The browser's address bar, in one.
  AddressRouter? _router;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final navigation = Navigation.of(context)..target = this;
    if (navigation != _navigation) {
      _navigation?.episode.removeListener(_frontChanged);
      _navigation = navigation..episode.addListener(_frontChanged);
    }
    final library = Services.of(context).library;
    if (library != _library) {
      _library?.removeListener(_libraryChanged);
      _library = library..addListener(_libraryChanged);
      _railWidth = library.sidebarWidth;
    }
    final feeds = Services.of(context).feeds;
    if (feeds != _feeds) {
      _feeds?.removeListener(_followingChanged);
      _feeds = feeds..addListener(_followingChanged);
    }
    _following = _follows();
    final router = switch (Router.maybeOf(context)?.routerDelegate) {
      final AddressRouter router => router,
      _ => null,
    };
    if (router != _router) {
      _router?.onBrowse = null;
      _router = router?..onBrowse = (address) => unawaited(_browse(address));
      // The address the browser opened the app at, now, before the first
      // frame: that frame is its page, not Listen Now under its address until
      // a later one, which a page the browser stops drawing (a tab out of
      // sight) may never get to.
      if (router?.pending case final address?) {
        router!.pending = null;
        unawaited(_browse(address));
      }
    }
    _lifecycle;
    final s = Services.of(context);
    if (s.sync != _sync) {
      if (_sync?.onCheckoutPlan == _checkoutPlanArrived) _sync?.onCheckoutPlan = null;
      _sync = s.sync..onCheckoutPlan = _checkoutPlanArrived;
    }
    final state = WidgetsBinding.instance.lifecycleState;
    _lifecycleState ??= state;
    if (state != AppLifecycleState.hidden) s.sync.cameToFront();
    if (state case null || AppLifecycleState.inactive || AppLifecycleState.resumed) s.analytics.cameToFront();
  }

  /// Confirms a plan that just arrived from Stripe Checkout. An RSS plan
  /// opens its welcome sheet once, which offers an RSS feed for every YouTube
  /// show already followed (rss_sheet.dart).
  void _checkoutPlanArrived(User user) {
    if (!mounted) return;
    if (hasCloud(user)) {
      unawaited(showRssWelcome(context, user));
      return;
    }
    tell(context, '${planName(user)} is active. Follow any YouTube channel or playlist to keep it in sync.');
  }

  /// A sidebar show unfollowed leaves for the Library, where it was.
  void _libraryChanged() {
    final id = _sidebarShow;
    if (id != null && _library?.podcast(id) == null) _go(Section.library);
    _followingChanged();
    // A show's address may say what it's called.
    _frontChanged();
  }

  bool _follows() => switch ((_library, _feeds)) {
    (final library?, final feeds?) => library.podcasts.isNotEmpty || pendingFeeds(library, feeds.feeds).isNotEmpty,
    _ => false,
  };

  void _followingChanged() {
    final following = _follows();
    if (following != _following) setState(() => _following = following);
  }

  bool _reporting = false;

  /// Addresses the browser went to being opened: what's in front on the way
  /// there isn't where the listener is going.
  int _browsing = 0;

  /// Tells the address bar, after the frame, where the window is now.
  void _frontChanged() {
    if (_router == null || _reporting) return;
    _reporting = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _reporting = false;
      if (mounted && _browsing == 0) _router?.show(_address());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Where the window is: the open episode's address, or the page in
  /// front's, or the nearest under it with one, or its section's.
  String _address() {
    final s = Services.of(context);
    if (_navigation?.episode.value case final id?) {
      if (s.library.episode(id) case final e?) {
        if (episodeAddress(e, s.library.podcast(e.podcastId)) case final address?) return address;
      }
    }
    final pages = _sidebarShow == null ? _pages[_section]! : _showPages;
    return _addressAt(pages, pages.routes.length - 1);
  }

  /// The address of [pages]' route [at] once it's in front.
  String _addressAt(_Pages pages, int at) {
    for (var i = at; i >= 0; i--) {
      if (pages.routes[i].settings.arguments case final Widget page) {
        if (pageAddress(context, page) case final address?) return address;
      }
    }
    if (pages == _showPages) return Section.library.path;
    return _pages.entries.firstWhere((e) => e.value == pages).key.path;
  }

  /// Opens [address], where the browser went: back to its page if a stack
  /// still has it, the one in front first, or afresh. What opens at once
  /// opens before this returns, the first frame's address before that frame.
  Future<void> _browse(String address) async {
    final named = parseAppAddress(Uri.parse(address)) ?? const SectionAddress('/');
    final to = switch (named) {
      SectionAddress(:final path) => path,
      _ => address,
    };
    if (_address() == to) return;
    _browsing++;
    try {
      // Now Playing, a dialog over the window close.
      Navigator.of(context).popUntil((r) => r.isFirst);
      // An episode's page is its show's, with its sheet over it.
      final (page, episode) = switch (named) {
        PodcastAddress(episode: final guid?) => (Uri.parse(to).path, guid),
        _ => (to, null),
      };
      final stacks = [
        if (_sidebarShow != null) (section: null, pages: _showPages, navigator: _showNavigator),
        for (final section in [if (_sidebarShow == null) _section, ...Section.values.where((s) => _sidebarShow != null || s != _section)])
          (section: section, pages: _pages[section]!, navigator: _navigators[section]!),
      ];
      for (final (:section, :pages, :navigator) in stacks) {
        for (var i = pages.routes.length - 1; i >= 0; i--) {
          final route = pages.routes[i];
          if (route is! PageRoute || _addressAt(pages, i) != page) continue;
          if (section != null) {
            setState(() {
              _section = section;
              _sidebarShow = null;
            });
          }
          // A sheet over it closes too.
          navigator.currentState?.popUntil((r) => r == route);
          if (named is PodcastAddress && (episode != null || named.startAt != null)) {
            final s = Services.of(context);
            final show = switch (named.hostedId) {
              final id? => s.library.ownByFeed(id) ?? s.library.podcastByUrl('listenjar:public/$id'),
              null => null,
            } ?? s.library.podcastByUrl(named.feed.toString());
            if (show != null) openEpisodeOver(Navigator.of(context), show, episode, startAt: named.startAt);
          }
          return;
        }
      }
      if (!openAppAddressNow(context, named)) {
        // A podcast whose feed comes first, which Opening it… says once the
        // frame being built is out.
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) await openAppAddress(context, named);
      }
    } finally {
      // Where it opened, in place of the address it was asked for: its
      // canonical spelling, or where the window stayed.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _browsing--;
        if (mounted && _browsing == 0 && _router != null) Router.neglect(context, () => _router?.show(_address()));
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }
  }

  @override
  void openSection(String path) => switch (SettingsPane.at(path)) {
    final pane? => openSettings(pane),
    null when path == '/up-next' => openUpNext(),
    null => _go(Section.values.where((s) => s.path == path).firstOrNull ?? Section.home),
  };

  @override
  void initState() {
    super.initState();
    widget.links.addListener(_linksArrived);
    // Links from the launch wait for the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _linksArrived());
    // Back from Google's page, in a browser: where the listener left from,
    // the plans, or the account's page or its sign-in methods in Settings,
    // says how it went.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final plans = takePlansReturn();
      if (!mounted || !Services.of(context).account.cameBackFromSignIn) return;
      plans == null
        ? openSettings(Services.of(context).account.cameBackToConnect ? SettingsPane.signInMethods : SettingsPane.account)
        : unawaited(showPlansAgain(context, plans));
    });
    // The macOS menus' items (macos/Runner/AppDelegate.swift). Settings…
    // closes Now Playing and any dialog over the shell first.
    _menu.setMethodCallHandler((call) async {
      if (!mounted) return;
      switch (call.method) {
        case 'settings':
          Navigator.of(context).popUntil((route) => route.isFirst);
          openSettings();
        case 'support':
          await contactSupport(context);
      }
    });
  }

  static const _menu = MethodChannel('listenjar/menu');

  bool _opening = false;

  /// Opens shared links one at a time, the latest of those waiting.
  Future<void> _linksArrived() async {
    if (_opening) return;
    _opening = true;
    try {
      while (mounted) {
        final link = widget.links.next();
        if (link == null) break;
        await openLink(context, link);
      }
    } finally {
      _opening = false;
    }
  }

  /// [navigator]'s top route; popUntil stops at once without popping it.
  static Route<Object?>? _top(NavigatorState navigator) {
    Route<Object?>? top;
    navigator.popUntil((route) {
      top = route;
      return true;
    });
    return top;
  }

  @override
  void dispose() {
    widget.links.removeListener(_linksArrived);
    _menu.setMethodCallHandler(null);
    if (_navigation?.target == this) _navigation?.target = null;
    _navigation?.episode.removeListener(_frontChanged);
    _router?.onBrowse = null;
    _library?.removeListener(_libraryChanged);
    _feeds?.removeListener(_followingChanged);
    if (_sync?.onCheckoutPlan == _checkoutPlanArrived) _sync?.onCheckoutPlan = null;
    _lifecycle.dispose();
    search.dispose();
    _showing.dispose();
    _railScroll.dispose();
    super.dispose();
  }

  void _go(Section section) {
    if (section == _section && _sidebarShow == null) {
      // A second tap goes back to the section's first page; on Search it
      // also puts the caret in the field, as Apple Podcasts does.
      _navigators[section]!.currentState?.popUntil((r) => r.isFirst);
      if (section == Section.search) search.focus();
      return;
    }
    setState(() {
      _section = section;
      _sidebarShow = null;
    });
  }

  /// The sidebar as wide as asked, kept once its edge is let go; null puts
  /// back its own width.
  void _resize(double? width) {
    setState(() => _railWidth = width);
    if (!_resizing) _library?.sidebarWidth = width;
  }

  void _dragging(bool resizing) {
    setState(() => _resizing = resizing);
    if (!resizing) _library?.sidebarWidth = _railWidth;
  }

  /// Puts [show] in the middle in place of whatever was there, with nothing
  /// behind it; picked again, it goes back to the show's own page.
  void _goShow(Podcast show) {
    if (show.id == _sidebarShow) {
      _showNavigator.currentState?.popUntil((r) => r.isFirst);
      return;
    }
    setState(() {
      _sidebarShow = show.id;
      _showNavigator = GlobalKey();
      _showPages = _Pages(_frontChanged);
    });
  }

  /// Opens [show] in Library, in place of what was open there, from an iPhone
  /// Duo's sidebar: its tabs are a phone's, and with the phone closed the show
  /// is still in front, a step back from Library. Picked again, it goes back
  /// to the show's own page.
  void _openFollowed(Podcast show) {
    final navigator = _navigators[Section.library]!.currentState;
    final open = _pages[Section.library]!.routes.skip(1).firstOrNull;
    setState(() {
      _section = Section.library;
      _sidebarShow = null;
    });
    if (open?.settings.arguments case ShowPage(podcastId: final id) when id == show.id) {
      navigator?.popUntil((r) => r == open);
    } else {
      unawaited(navigator?.pushAndRemoveUntil(_SwapRoute(ShowPage(podcastId: show.id)), (r) => r.isFirst));
    }
  }

  /// A show picked in the sidebar.
  void _pick(Podcast show) => DuoWindow.barOf(context) == null ? _goShow(show) : _openFollowed(show);

  /// The sidebar's row the listener is at: the one walked to while its page
  /// is in front, otherwise the one with the pill.
  _RailRow _railAt(List<_RailRow> rows) {
    if (_walked case (:final row, :final page)?) {
      final front = _front;
      if (rows.contains(row) && (page == null || front != null && _top(front) == page)) return row;
    }
    return rows.where((row) => switch (row) {
      (section: _, show: final show?, feed: _) => show == _showing.show,
      (section: _, show: _, feed: final feed?) => feed == _showing.feed,
      _ => false,
    }).firstOrNull ?? switch (_sidebarShow) {
      final show? when rows.contains(_showRow(show)) => _showRow(show),
      _ => _sectionRow(_section),
    };
  }

  /// Opens the sidebar's row [by] rows below the listener's, around its ends.
  void _walk(int by) {
    final s = Services.of(context);
    final shows = s.library.podcasts;
    final rows = [
      for (final section in _railSections) _sectionRow(section),
      for (final show in shows) _showRow(show.id),
      for (final feed in pendingFeeds(s.library, s.feeds.feeds)) _feedRow(feed.id),
      _sectionRow(Section.settings),
    ];
    final to = (rows.indexOf(_railAt(rows)) + by) % rows.length;
    final row = rows[to];
    switch (row) {
      case (section: final section?, show: _, feed: _):
        _go(section);
      case (section: _, show: final show?, feed: _):
        _pick(shows.firstWhere((p) => p.id == show));
      case (section: _, show: _, feed: final feed?):
        openFeed(feed);
    }
    _walked = (row: row, page: null);
    // Around an end, the list may not have built the row yet: near enough
    // to it first.
    if (row.section != Section.settings && _railKeys[row]?.currentContext == null && _railScroll.hasClients) {
      _railScroll.jumpTo(_railScroll.position.maxScrollExtent * to / (rows.length - 2));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _walked?.row != row) return;
      final front = _front;
      if (front != null) _walked = (row: row, page: _top(front));
      _railKeys[row]?.currentContext?.findRenderObject()?.showOnScreen();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// The sidebar show's first page.
  Widget _sidebarShowPage(int id) => ShowPage(podcastId: id);

  @override
  void openShow(int podcastId) => switch (Services.of(context).library.podcast(podcastId)?.tabOf) {
    // Its page is the channel's.
    (final channel, final tab) => openYouTube(channelLink(channel, tab: tab)),
    null => _openPage(ShowPage(podcastId: podcastId)),
  };

  @override
  void openYouTube(YouTubeLink link, {Duration? startAt}) => _openPage(youtubePage(context, link, startAt: startAt));

  void _openPage(Widget page) {
    if (_sidebarShow != null) {
      _front?.push(pageRoute(page));
    } else {
      _push(_section == Section.settings ? Section.library : _section, [page]);
    }
  }

  @override
  void openFeed(String feedId) => _push(Section.library, [ShowPage.feed(feedId: feedId)], fresh: true);

  /// Settings as it was left, or on [pane]'s page, over the pages it opens
  /// from.
  @override
  void openSettings([SettingsPane? pane]) => pane == null
    ? _go(Section.settings)
    : _push(Section.settings, [if (pane.over case final over?) SettingsPanePage(over), SettingsPanePage(pane)], fresh: true);

  /// Shows [section] with [pages] on top, the last in front; [fresh] first
  /// goes back to the section's first page.
  void _push(Section section, List<Widget> pages, {bool fresh = false}) {
    setState(() {
      _section = section;
      _sidebarShow = null;
    });
    // Before the first frame, while the stack isn't there yet: it starts
    // with the pages on its first one, so that frame shows them.
    if (_navigators[section]!.currentState == null) {
      _starting[section] = pages;
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final navigator = _navigators[section]!.currentState;
      if (fresh) navigator?.popUntil((r) => r.isFirst);
      for (final page in pages) {
        navigator?.push(pageRoute(page));
      }
    });
  }

  @override
  void openNowPlaying() => unawaited(showNowPlaying(context));

  // After the frame: a browser may open the app at its address, before the
  // window's first.
  @override
  void openUpNext() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) showUpNext(context);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void openPlans({String? title}) =>
    unawaited(title == null ? showPlans(context, from: PlansFrom.control) : showPlans(context, from: PlansFrom.control, title: title));

  @override
  void openNewPodcast() => unawaited(createPodcast(context));

  @override
  void openSearch({String? query, bool? youtube}) {
    _navigators[Section.search]!.currentState?.popUntil((r) => r.isFirst);
    setState(() {
      _section = Section.search;
      _sidebarShow = null;
    });
    search.ask(query: query, youtube: youtube);
  }

  Widget _root(Section section) => switch (section) {
    Section.home => const HomePage(),
    Section.library => const LibraryPage(),
    Section.search => SearchPage(request: search),
    Section.downloads => const DownloadsPage(),
    Section.settings => const SettingsPage(),
  };

  /// Each section's stack, kept while another shows, and the sidebar's
  /// show over them all.
  Widget _stacks() => IndexedStack(
    index: _sidebarShow == null ? _section.index : Section.values.length,
    children: [
      for (final section in Section.values)
        HeroControllerScope.none(
          child: Navigator(
            key: _navigators[section],
            observers: [_pages[section]!],
            onGenerateInitialRoutes: (_, _) => [
              _fadeRoute(_root(section)),
              for (final page in _starting.remove(section) ?? const <Widget>[]) pageRoute(page),
            ],
          ),
        ),
      if (_sidebarShow case final show?)
        HeroControllerScope.none(
          child: Navigator(
            key: _showNavigator,
            observers: [_showPages],
            onGenerateRoute: (_) => _fadeRoute(_sidebarShowPage(show)),
          ),
        ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final window = MediaQuery.sizeOf(context).width;
    final wide = window >= wideWidth;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final s = Services.of(context);
    // An iPhone Duo's tabs, on its side, which the page runs on under.
    final bar = DuoWindow.barOf(context);
    final padding = DuoWindow.paddingOf(context);
    final start = bar == null ? 0.0 : padding.left;
    final rail = wide && (bar == null || _following);
    // Half closed, as a book, its sidebar has one page and what's open the
    // other.
    final book = switch (foldOf(context)) {
      (:final at, upright: true, bent: true) when bar != null && rail => at,
      _ => null,
    };
    final railWidth = book != null ? book.left - start - _railInset : _railFit(_railWidth ?? _railDefault, window - start - padding.right);
    // Where the sidebar ends: pages pad their left by this.
    final railEdge = book?.right ?? (rail ? start + _railInset + railWidth : start);
    // A section or the sidebar's show may have come to the front.
    _frontChanged();
    return Keys(
      bindings: [
        (on: SingleActivator(LogicalKeyboardKey.keyF, meta: mac, control: !mac), run: () => openSearch(), typing: true),
        (on: SingleActivator(LogicalKeyboardKey.keyL, meta: mac, control: !mac), run: () => openSearch(), typing: true),
        (on: SingleActivator(LogicalKeyboardKey.bracketLeft, meta: mac, control: !mac), run: () => _front?.maybePop(), typing: true),
        for (final (i, section) in _railSections.indexed)
          (on: SingleActivator(LogicalKeyboardKey(LogicalKeyboardKey.digit1.keyId + i), meta: mac, control: !mac), run: () => _go(section), typing: true),
        // In a text field too: Search's takes focus as it opens, and the walk
        // goes on through it.
        if (wide) ...[
          (on: const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true), run: () => _walk(-1), typing: true),
          (on: const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true), run: () => _walk(1), typing: true),
        ],
        (on: SingleActivator(LogicalKeyboardKey.arrowLeft, meta: mac, control: !mac), run: () => unawaited(s.player.rewind()), typing: false),
        (on: SingleActivator(LogicalKeyboardKey.arrowRight, meta: mac, control: !mac), run: () => unawaited(s.player.fastForward()), typing: false),
        if (hasVolume) (on: const SingleActivator(LogicalKeyboardKey.keyM), run: () => unawaited(s.player.toggleMute()), typing: false),
      ],
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) async {
          if (didPop) return;
          final navigator = _front;
          if (navigator != null && await navigator.maybePop()) return;
          if (_section != Section.home || _sidebarShow != null) _go(Section.home);
        },
        child: notesOver(context, left: wide ? railEdge : start, right: bar == null && !wide ? 0 : padding.right, above: wide ? _miniPlayer : 0, child: _barred(bar, Scaffold(
          body: wide
            ? Stack(children: [
                // The page fills the window and runs on under the
                // sidebar's glass; it pads its left by the sidebar and its
                // bottom by the mini player floating over it (MediaQuery
                // padding), so a show's sleeve and glow carry on under
                // both. macOS's window buttons sit in the sidebar, so the
                // page needn't clear them.
                Positioned.fill(
                  child: MediaQuery(
                    data: MediaQuery.of(context).copyWith(
                      padding: padding.copyWith(
                        left: railEdge,
                        top: mac ? 0 : padding.top,
                        bottom: padding.bottom + _miniPlayer,
                      ),
                    ),
                    child: _ShowingScope(showing: _showing, child: _stacks()),
                  ),
                ),
                Positioned(
                  left: railEdge,
                  right: padding.right,
                  bottom: padding.bottom,
                  child: _OnHeight(
                    onHeight: (h) => setState(() => _miniPlayer = h),
                    // A book's page is as narrow as a phone.
                    child: MiniPlayer(wide: book == null),
                  ),
                ),
                if (rail)
                  Positioned(
                    left: start + _railInset,
                    top: _railInset,
                    bottom: math.max(_railInset, padding.bottom),
                    width: railWidth + _railGrip,
                    child: _Sidebar(
                      section: _sidebarShow == null ? _section : null,
                      sections: bar == null,
                      showing: _showing,
                      scroll: _railScroll,
                      rowKey: (row) => _railKeys.putIfAbsent(row, GlobalKey.new),
                      onGo: _go,
                      onShow: _pick,
                      width: railWidth,
                      // The fold is where a half closed phone has the edge.
                      onResize: book != null ? null : (width) => _resize(width == null ? null : _railFit(width, window - start - padding.right)),
                      onDragging: _dragging,
                    ),
                  ),
                // Dragged past its limits, the edge leaves the pointer:
                // it keeps its cursor, and nothing under it lights up.
                if (_resizing)
                  const Positioned.fill(child: MouseRegion(cursor: SystemMouseCursors.resizeColumn)),
              ])
            // No top inset here: a show's artwork runs under the status
            // bar; pages pad themselves by it (PageBody, SleevePage), and by
            // an iPhone Duo's tabs, which it runs under too.
            : bar != null
            ? MediaQuery(
                data: MediaQuery.of(context).copyWith(padding: padding),
                child: _ShowingScope(showing: _showing, child: _stacks()),
              )
            : SafeArea(top: false, bottom: false, child: _ShowingScope(showing: _showing, child: _stacks())),
          // The page runs on under the mini player and the tab bar, and
          // pads its end by their height (Scaffold's MediaQuery padding).
          extendBody: !wide,
          bottomNavigationBar: wide
            ? null
            : bar != null
            ? Padding(
                padding: padding.copyWith(top: 0),
                child: const MiniPlayer(wide: false),
              )
            : Column(mainAxisSize: MainAxisSize.min, children: [
                const MiniPlayer(wide: false),
                _PhoneBar(section: _section, onGo: _go),
              ]),
        ))),
      ),
    );
  }

  /// [page] with an iPhone Duo's tabs over it, at the foot of the room for
  /// them, by the thumb. Over the whole window, so a keyboard covers them, as
  /// it does a phone's.
  Widget _barred(BarSide? bar, Widget page) => Stack(children: [
    // Keyed: the page stays as the phone opens and the tabs go.
    Positioned.fill(key: const ValueKey('page'), child: page),
    if (bar case (left: _, :final room))
      Positioned.fromRect(
        rect: Rect.fromLTRB(room.left, math.max(room.top, room.bottom - _SideBar.height), room.right, room.bottom),
        child: _SideBar(section: _section, showing: _showing, onGo: _go),
      ),
  ]);
}

/// A stack's routes, bottom first, as its navigator says; [changed] on each
/// change.
final class _Pages extends NavigatorObserver {
  _Pages(this.changed);
  final VoidCallback changed;
  final routes = <Route<Object?>>[];

  @override
  void didPush(Route<Object?> route, Route<Object?>? previousRoute) {
    routes.add(route);
    changed();
  }

  @override
  void didPop(Route<Object?> route, Route<Object?>? previousRoute) {
    routes.remove(route);
    changed();
  }

  @override
  void didRemove(Route<Object?> route, Route<Object?>? previousRoute) {
    routes.remove(route);
    changed();
  }

  @override
  void didReplace({Route<Object?>? newRoute, Route<Object?>? oldRoute}) {
    final at = oldRoute == null ? -1 : routes.indexOf(oldRoute);
    if (newRoute == null) {
      routes.remove(oldRoute);
    } else if (at < 0) {
      routes.add(newRoute);
    } else {
      routes[at] = newRoute;
    }
    changed();
  }
}

/// What search should show when another screen opens it.
final class SearchRequest extends ChangeNotifier {
  String? query;

  /// YouTube or the podcast directory; null for the one it last asked.
  bool? youtube;

  /// How many times [ask] was called; [focus] leaves it be.
  int asked = 0;

  void ask({String? query, bool? youtube}) {
    this.query = query;
    this.youtube = youtube;
    asked++;
    notifyListeners();
  }

  /// Puts the caret in search's field, and the keyboard up, keeping what
  /// it searches.
  void focus() => notifyListeners();
}

/// A row of the sidebar, as [Showing] knows pages: a section, a show by its
/// id or a Listenjar feed by its.
typedef _RailRow = ({Section? section, int? show, String? feed});

_RailRow _sectionRow(Section section) => (section: section, show: null, feed: null);
_RailRow _showRow(int id) => (section: null, show: id, feed: null);
_RailRow _feedRow(String id) => (section: null, show: null, feed: id);

/// The sections over the sidebar's shows; Settings is under them.
const _railSections = [Section.home, Section.library, Section.search, Section.downloads];

// The sidebar: a glass panel floating over the page's left, inset from the
// window's edges (DESIGN.md "Sidebar"). It takes the page's tone: light
// glass over paper, dark over a sleeve's ink, crossfading as pages change.
const _railInset = 10.0;
const _railDefault = 216.0;
const _railMin = 180.0;
const _railMax = 400.0;

/// How far past the panel its edge can be taken hold of: inside the page's
/// own gutter, so over nothing it shows.
const _railGrip = 12.0;

/// [width], in whole points, within the sidebar's limits, leaving the page
/// beside it no less than the narrowest wide window does.
double _railFit(double width, double window) =>
  width.clamp(_railMin, math.max(_railMin, math.min(_railMax, window - (wideWidth - _railDefault)))).roundToDouble();

const _railRadius = 18.0;

/// What the page in front is, for the chrome floating over it: whether it's
/// on ink, and which show it's of. Pages say so with [Shown].
final class Showing extends ChangeNotifier {
  final _pages = <State, ({bool onInk, int? show, String? feed})>{};

  bool get onInk => _pages.values.any((p) => p.onInk);
  int? get show => _pages.values.map((p) => p.show).nonNulls.firstOrNull;

  /// The Listenjar feed the page is of, by id.
  String? get feed => _pages.values.map((p) => p.feed).nonNulls.firstOrNull;

  void _set(State page, ({bool onInk, int? show, String? feed})? what) {
    final before = (onInk, show, feed);
    if (what == null) {
      _pages.remove(page);
    } else {
      _pages[page] = what;
    }
    if ((onInk, show, feed) != before) notifyListeners();
  }

  /// The window goes with its pages, which say so after the frame: by then
  /// nothing is in front, and there's nobody to tell.
  @override
  void dispose() {
    _pages.clear();
    super.dispose();
  }
}

final class _ShowingScope extends InheritedWidget {
  const _ShowingScope({required this.showing, required super.child});
  final Showing showing;

  @override
  bool updateShouldNotify(_ShowingScope old) => showing != old.showing;
}

/// Tells the window's chrome what [child] is while it's in front: its
/// route on top, in the section showing.
final class Shown extends StatefulWidget {
  const Shown({super.key, this.onInk = false, this.show, this.feed, required this.child});
  final bool onInk;

  /// The show the page is of.
  final int? show;

  /// The Listenjar feed the page is of: a podcast of the listener's that
  /// isn't a show here yet, its first episode still on its way up.
  final String? feed;
  final Widget child;

  @override
  State<Shown> createState() => _ShownState();
}

final class _ShownState extends State<Shown> {
  Showing? _showing;

  @override
  Widget build(BuildContext context) {
    _showing = context.getInheritedWidgetOfExactType<_ShowingScope>()?.showing;
    final front = (ModalRoute.isCurrentOf(context) ?? true) && Visibility.of(context);
    final what = front ? (onInk: widget.onInk, show: widget.show, feed: widget.feed) : null;
    // After the frame: the sidebar may have built already.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showing?._set(this, what);
    });
    return widget.child;
  }

  @override
  void dispose() {
    final showing = _showing;
    WidgetsBinding.instance.addPostFrameCallback((_) => showing?._set(this, null));
    super.dispose();
  }
}

/// The sidebar's colours on paper ([t] 0) or ink ([t] 1).
final class _RailTone {
  _RailTone(double t)
    : tint = Color.lerp(const Color(0xB8FFFFFF), const Color(0x73121319), t)!,
      edge = Color.lerp(brand.line, brand.inkLine, t)!,
      shadow = Color.lerp(const Color(0x14171A38), const Color(0x59000000), t)!,
      fg = Color.lerp(brand.fg, brand.snow, t)!,
      soft = Color.lerp(brand.fgSoft, brand.snowSoft, t)!,
      faint = Color.lerp(brand.fgFaint, brand.snowFaint, t)!,
      accent = Color.lerp(brand.accent, brand.accentLight, t)!,
      held = Color.lerp(const Color(0x121C1D20), const Color(0x1FFFFFFF), t)!,
      hover = Color.lerp(const Color(0x091C1D20), const Color(0x0FFFFFFF), t)!;
  final Color tint, edge, shadow, fg, soft, faint, accent, held, hover;
}

/// What floats over the page, in the tone of the page in front.
Widget _toned(Showing showing, Widget Function(BuildContext context, _RailTone tone) builder) => ListenableBuilder(
  listenable: showing,
  builder: (context, _) => TweenAnimationBuilder<double>(
    // In dark mode every page is ink.
    tween: Tween(end: showing.onInk || brand.Surface.of(context).onInk ? 1 : 0),
    duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : brand.toneSpeed,
    curve: brand.easeOutExpo,
    builder: (context, t, _) => builder(context, _RailTone(t)),
  ),
);

/// The glass [child] floats over the page on, [radius] round its corners.
Widget _glassPanel(_RailTone tone, double radius, Widget child) => DecoratedBox(
  decoration: BoxDecoration(
    borderRadius: BorderRadius.circular(radius),
    boxShadow: [BoxShadow(color: tone.shadow, offset: const Offset(0, 8), blurRadius: 28, spreadRadius: -10)],
  ),
  child: Stack(children: [
    Positioned.fill(
      child: Glass(
        tint: tone.tint,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(radius), side: BorderSide(color: tone.edge)),
      ),
    ),
    child,
  ]),
);

final class _Sidebar extends StatelessWidget {
  const _Sidebar({
    required this.section,
    required this.sections,
    required this.showing,
    required this.scroll,
    required this.rowKey,
    required this.onGo,
    required this.onShow,
    required this.width,
    required this.onResize,
    required this.onDragging,
  });

  /// The section in front; null while a show the sidebar opened is.
  final Section? section;

  /// Whether the sections are in it, over the shows; else the shows alone
  /// ([sidebarHasSections]).
  final bool sections;
  final Showing showing;
  final ScrollController scroll;
  final Key Function(_RailRow) rowKey;
  final void Function(Section) onGo;
  final void Function(Podcast) onShow;

  /// The panel's width; the space past it is its edge's, to drag, unless it
  /// stays as it is.
  final double width;
  final ValueChanged<double?>? onResize;
  final ValueChanged<bool> onDragging;

  @override
  Widget build(BuildContext context) => _toned(showing, (context, tone) => Stack(children: [
    Positioned(left: 0, top: 0, bottom: 0, width: width, child: _panel(context, tone)),
    if (onResize case final onResize?)
      Positioned(
        right: 0,
        // Below macOS's titlebar, whose drags move the window.
        top: math.max(MediaQuery.paddingOf(context).top - _railInset, _railRadius),
        bottom: _railRadius,
        width: _railGrip + 2,
        child: _RailEdge(tone: tone, width: width, onResize: onResize, onDragging: onDragging),
      ),
  ]));

  Widget _panel(BuildContext context, _RailTone tone) {
    final s = Services.of(context);
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    return _glassPanel(tone, _railRadius, Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      // macOS's window buttons sit in the panel's top; elsewhere the
      // mark does. Either way it's the window's handle.
      if (sections) GestureDetector(
        behavior: HitTestBehavior.translucent,
        onPanStart: (_) => windowCommand('startDrag'),
        onDoubleTap: () => windowCommand('zoom'),
        child: mac
          ? SizedBox(height: math.max(MediaQuery.paddingOf(context).top - _railInset, 18))
          : Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
              child: Align(alignment: Alignment.centerLeft, child: logo(height: 20)),
            ),
      ),
      Expanded(
        child: ListenableBuilder(
          listenable: Listenable.merge([s.library, s.feeds]),
          builder: (context, _) {
            final downloading = s.library.unfinishedDownloads().length;
            final shows = s.library.podcasts;
            final pending = pendingFeeds(s.library, s.feeds.feeds);
            return ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), children: [
              if (sections) for (final item in _railSections)
                _RailItem(
                  key: rowKey(_sectionRow(item)),
                  tone: tone,
                  // A show in front takes the pill; its section keeps
                  // its accent.
                  selected: item == section && !shows.any((p) => p.id == showing.show) && !pending.any((f) => f.id == showing.feed),
                  icon: GlyphIcon(item.icon, size: 18, color: item == section ? tone.accent : tone.soft),
                  label: item.label,
                  count: switch (item) {
                    Section.downloads when downloading > 0 => '$downloading',
                    _ => null,
                  },
                  onTap: () => onGo(item),
                ),
              if (shows.isNotEmpty || pending.isNotEmpty) ...[
                Padding(
                  padding: sections ? const EdgeInsets.fromLTRB(10, 20, 10, 6) : const EdgeInsets.fromLTRB(10, 16, 10, 8),
                  // Alone, it's the panel's title.
                  child: Text('Following', style: sections
                    ? Theme.of(context).textTheme.labelSmall!.copyWith(color: tone.faint, fontSize: 11.5, fontWeight: FontWeight.w600)
                    : Theme.of(context).textTheme.titleSmall!.copyWith(color: tone.fg, fontSize: 15, fontWeight: FontWeight.w700)),
                ),
                for (final show in shows)
                  _RailItem(
                    key: rowKey(_showRow(show.id)),
                    tone: tone,
                    selected: show.id == showing.show,
                    icon: Artwork(url: show.artworkUrl, title: show.title, size: sections ? 22 : 30, radius: sections ? 5 : 7),
                    label: show.title,
                    tall: !sections,
                    onTap: () => onShow(show),
                  ),
                for (final feed in pending)
                  _RailItem(
                    key: rowKey(_feedRow(feed.id)),
                    tone: tone,
                    selected: feed.id == showing.feed,
                    icon: Artwork(url: feed.imageUrl, title: feed.title, size: sections ? 22 : 30, radius: sections ? 5 : 7),
                    label: feed.title,
                    tall: !sections,
                    onTap: () => Navigation.of(context).openFeed(feed.id),
                  ),
              ],
            ]);
          },
        ),
      ),
      if (sections) Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
        child: _RailItem(
          tone: tone,
          selected: section == Section.settings,
          icon: GlyphIcon(Section.settings.icon, size: 18, color: section == Section.settings ? tone.accent : tone.soft),
          label: Section.settings.label,
          onTap: () => onGo(Section.settings),
        ),
      ),
    ]));
  }
}

/// An iPhone Duo's tabs: the phone bar's, down the side iOS puts an app's
/// bars, on the sidebar's glass. Icons alone, as iOS has them there: a word
/// under each would be cut short.
final class _SideBar extends StatelessWidget {
  const _SideBar({required this.section, required this.showing, required this.onGo});
  final Section section;
  final Showing showing;
  final void Function(Section) onGo;

  static const _pad = 4.0;
  static const _each = 52.0;
  static final height = _each * _phoneSections.length + 2 * _pad;

  @override
  Widget build(BuildContext context) {
    // Downloads live in Library on phones.
    final at = _phoneSections.contains(section) ? section : Section.library;
    final speed = MediaQuery.disableAnimationsOf(context) ? Duration.zero : brand.quick;
    return _toned(showing, (context, tone) => _glassPanel(tone, 28, Padding(
      padding: const EdgeInsets.all(_pad),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final item in _phoneSections)
          Expanded(
            child: Tooltip(
              message: item.label,
              excludeFromSemantics: true,
              child: Semantics(
                button: true,
                selected: item == at,
                label: item.label,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onGo(item),
                  child: AnimatedContainer(
                    duration: speed,
                    curve: brand.easeOutExpo,
                    decoration: BoxDecoration(
                      color: item == at ? tone.held : tone.held.withValues(alpha: 0),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Center(child: GlyphIcon(item.icon, size: 24, color: item == at ? tone.accent : tone.fg)),
                  ),
                ),
              ),
            ),
          ),
      ]),
    )));
  }
}

/// The sidebar's right edge: dragged, it resizes the panel; double-clicked,
/// it puts back the panel's own width.
final class _RailEdge extends StatefulWidget {
  const _RailEdge({required this.tone, required this.width, required this.onResize, required this.onDragging});
  final _RailTone tone;
  final double width;
  final ValueChanged<double?> onResize;
  final ValueChanged<bool> onDragging;

  @override
  State<_RailEdge> createState() => _RailEdgeState();
}

final class _RailEdgeState extends State<_RailEdge> {
  bool _hover = false;

  /// The panel's width less the pointer's x, as the drag began: the edge
  /// stays under the pointer, and waits for it past a limit. Null when not
  /// dragged.
  double? _from;

  void _end() {
    if (_from == null) return;
    setState(() => _from = null);
    widget.onDragging(false);
  }

  @override
  Widget build(BuildContext context) {
    const step = 16.0;
    return Semantics(
      slider: true,
      label: 'Sidebar width',
      value: '${widget.width.round()}',
      increasedValue: '${(widget.width + step).round()}',
      decreasedValue: '${(widget.width - step).round()}',
      onIncrease: () => widget.onResize(widget.width + step),
      onDecrease: () => widget.onResize(widget.width - step),
      // Both let what's under them have the wheel, and a finger's scroll.
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        opaque: false,
        hitTestBehavior: HitTestBehavior.translucent,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          excludeFromSemantics: true,
          // Two fingers on a trackpad scroll.
          supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.touch, PointerDeviceKind.stylus, PointerDeviceKind.invertedStylus},
          dragStartBehavior: DragStartBehavior.down,
          onHorizontalDragStart: (d) {
            setState(() => _from = widget.width - d.globalPosition.dx);
            widget.onDragging(true);
          },
          onHorizontalDragUpdate: (d) {
            if (_from case final from?) widget.onResize(from + d.globalPosition.dx);
          },
          onHorizontalDragEnd: (_) => _end(),
          onHorizontalDragCancel: _end,
          onDoubleTap: () => widget.onResize(null),
          child: Align(
            alignment: Alignment.center,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _hover || _from != null ? 1 : 0,
                duration: MediaQuery.disableAnimationsOf(context) ? Duration.zero : brand.quick,
                curve: brand.easeOutExpo,
                child: Container(
                  width: 4,
                  height: 36,
                  decoration: BoxDecoration(color: widget.tone.faint, borderRadius: BorderRadius.circular(2)),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A row of the sidebar: a section, or a show by its artwork.
final class _RailItem extends StatefulWidget {
  const _RailItem({super.key, required this.tone, required this.selected, required this.icon, required this.label, required this.onTap, this.count, this.tall = false});
  final _RailTone tone;
  final bool selected;

  /// As tall as a finger needs.
  final bool tall;
  final Widget icon;
  final String label;
  final VoidCallback onTap;

  /// A plain number at the row's end: what's queued or downloading.
  final String? count;

  @override
  State<_RailItem> createState() => _RailItemState();
}

final class _RailItemState extends State<_RailItem> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final tone = widget.tone;
    final selected = widget.selected;
    return Semantics(
      selected: selected,
      button: true,
      label: widget.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            height: widget.tall ? 44 : 34,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: selected ? tone.held : _hover ? tone.hover : null,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(children: [
              SizedBox(width: widget.tall ? 30 : 22, child: Center(child: widget.icon)),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: text.labelLarge!.copyWith(fontSize: widget.tall ? 15 : 13.5, color: tone.fg, fontWeight: selected ? FontWeight.w600 : FontWeight.w500),
                ),
              ),
              if (widget.count case final count?)
                Text(
                  count,
                  style: text.labelSmall!.copyWith(color: tone.faint, fontSize: 12, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

final class _PhoneBar extends StatelessWidget {
  const _PhoneBar({required this.section, required this.onGo});
  final Section section;
  final void Function(Section) onGo;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final index = _phoneSections.indexOf(section);
    // The page it's over may be a sleeve, and Android's bar is under this one.
    return brand.bars(p, child: MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: _labelScale(context)),
      child: NavigationBarTheme(
        data: NavigationBarThemeData(
          backgroundColor: p.sheet,
          indicatorColor: p.tint,
          surfaceTintColor: p.sheet,
          labelTextStyle: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected)
            ? _selected.copyWith(color: p.fg)
            : TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: p.fgSoft)),
          iconTheme: WidgetStateProperty.resolveWith((states) => IconThemeData(
            color: states.contains(WidgetState.selected) ? p.link : p.fgSoft,
          )),
        ),
        child: NavigationBar(
          height: 64,
          // Downloads live in Library on phones.
          selectedIndex: index == -1 ? _phoneSections.indexOf(Section.library) : index,
          onDestinationSelected: (i) => onGo(_phoneSections[i]),
          destinations: [
            for (final s in _phoneSections)
              NavigationDestination(icon: GlyphIcon(s.icon), label: s.label),
          ],
        ),
      ),
    ));
  }

  static const _selected = TextStyle(fontSize: 12, fontWeight: FontWeight.w700);

  /// The listener's text size, as far as every label still fits its tab on
  /// one line: a small phone gives each of them hardly more than its width.
  static TextScaler _labelScale(BuildContext context) {
    final room = MediaQuery.sizeOf(context).width / _phoneSections.length - 4;
    final style = Theme.of(context).textTheme.bodyMedium!.merge(_selected);
    var widest = 0.0;
    for (final s in _phoneSections) {
      final painter = TextPainter(text: TextSpan(text: s.label, style: style), textDirection: TextDirection.ltr)..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return MediaQuery.textScalerOf(context).clamp(maxScaleFactor: room / widest);
  }
}

/// A section's scrolling page: a centred column with the dashboard's
/// gutters (DESIGN.md "Layout"), under a title bar that stays in sight
/// (DESIGN.md "Paper title bar").
final class PageBody extends StatefulWidget {
  const PageBody({
    super.key,
    this.title,
    this.back,
    this.actions = const [],
    required this.children,
    this.rows,
    this.maxWidth = 960,
    this.controller,
  });

  /// The page's name, large over [children], and in the bar once that has
  /// gone under it.
  final String? title;

  /// What the page under this one is called, for the way back to it; null on
  /// a section's first page.
  final String? back;

  /// Beside the large title.
  final List<Widget> actions;
  final List<Widget> children;

  /// A sliver under [children], for a list too long to build whole.
  final Widget? rows;
  final double maxWidth;
  final ScrollController? controller;

  @override
  State<PageBody> createState() => _PageBodyState();
}

final class _PageBodyState extends State<PageBody> {
  /// How tall the large title is: it wraps, and grows with the text size.
  final _title = ValueNotifier<double>(0);

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= wideWidth;
    // The sidebar floats over the page's left, an iPhone Duo's tabs over
    // either side, and an iPhone held sideways has its camera at either end
    // (MediaQuery padding).
    final EdgeInsets(:left, :top, :right, :bottom) = MediaQuery.paddingOf(context);
    final gutter = ((width - left - right) * 0.04).clamp(16.0, 40.0);
    final controls = top + (wide ? 16 : 6);
    // Where the page starts: under the way back, or where there's none, up
    // in the bar's place, which the bar has only once the title has left it.
    final start = widget.back != null ? controls + 48 : top + (defaultTargetPlatform == TargetPlatform.macOS && wide ? 40 : 24);
    return Scrollbar(
      controller: widget.controller,
      child: CustomScrollView(
        controller: widget.controller,
        primary: widget.controller == null,
        // Scrolling on a phone puts the keyboard away, as iOS and Android
        // pages do. Not on a computer: a trackpad's scroll is a drag too,
        // and would take focus out of the field being typed in.
        keyboardDismissBehavior: switch (defaultTargetPlatform) {
          TargetPlatform.iOS || TargetPlatform.android => ScrollViewKeyboardDismissBehavior.onDrag,
          _ => ScrollViewKeyboardDismissBehavior.manual,
        },
        slivers: [
          _SliverBar(
            start: start,
            height: controls + 52,
            child: _PageBar(
              title: widget.title,
              back: widget.back,
              controls: controls,
              gutter: gutter,
              under: _title,
              above: controls + 52 - start,
            ),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(left + gutter, 0, right + gutter, bottom + 40),
            // Every page starts at the same left edge; a narrower one ends
            // sooner instead of moving to the middle.
            sliver: SliverLayoutBuilder(
              builder: (context, box) {
                final column = math.min(box.crossAxisExtent, _columnWidth);
                final start = (box.crossAxisExtent - column) / 2;
                return SliverPadding(
                  padding: EdgeInsets.only(left: start, right: box.crossAxisExtent - start - math.min(column, widget.maxWidth)),
                  sliver: SliverMainAxisGroup(slivers: [
                    // One node to a screen reader, named by its text, as a
                    // ListView's child is.
                    SliverToBoxAdapter(
                      child: Semantics(
                        container: true,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          if (widget.title case final title?)
                            _OnHeight(onHeight: (h) => mounted ? _title.value = h : null, child: pageTitle(context, title, actions: widget.actions)),
                          ...widget.children,
                        ]),
                      ),
                    ),
                    ?widget.rows,
                  ]),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// The widest a page's column gets.
const _columnWidth = 960.0;

/// A [PageBody]'s title bar: the way [back], always there, and the page's
/// name once the large one has gone under it, on glass as soon as anything
/// has. Both come as far as the page has been pushed, and go the same way.
final class _PageBar extends StatelessWidget {
  const _PageBar({
    required this.title,
    required this.back,
    required this.controls,
    required this.gutter,
    required this.under,
    required this.above,
  });
  final String? title;
  final String? back;

  /// Where the controls start, from the page's top.
  final double controls;
  final double gutter;

  /// The large title's height, and how much of it starts out in the bar's
  /// place.
  final ValueListenable<double> under;
  final double above;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final EdgeInsets(:left, :right) = MediaQuery.paddingOf(context);
    final position = Scrollable.of(context).position;
    return LayoutBuilder(
      builder: (context, box) {
        // Over the page's column, as PageBody lays it out.
        final start = left + gutter + math.max(0.0, box.maxWidth - left - right - gutter * 2 - _columnWidth) / 2;
        return ListenableBuilder(
          listenable: Listenable.merge([position, under]),
          builder: (context, _) {
            final pushed = position.hasPixels ? math.max(0.0, position.pixels) : 0.0;
            // With a way back, the title starts right under it. Without,
            // the title is in the bar's own place, which is clear until
            // what's under the title gets there.
            final first = back == null ? math.max(0.0, under.value - above) : 0.0;
            final glass = ((pushed - first) / 16).clamp(0.0, 1.0);
            final named = ((pushed - first - under.value * 0.4) / 20).clamp(0.0, 1.0);
            return Stack(children: [
              // From the sidebar's edge: glass never sits on glass.
              if (glass > 0)
                Positioned(
                  left: DuoWindow.edgeOf(context),
                  top: 0,
                  right: 0,
                  bottom: 0,
                  child: Opacity(
                    opacity: glass,
                    child: Glass(tint: p.onInk ? brand.glassDark : brand.glassLight, bottom: BorderSide(color: p.line)),
                  ),
                ),
              Positioned(
                left: start - backInset,
                top: controls,
                right: right + gutter,
                height: 44,
                // A bar's height is its own, so its words grow only so far.
                child: MediaQuery.withClampedTextScaling(
                  maxScaleFactor: 1.5,
                  child: NavigationToolbar(
                    leading: switch (back) { null => null, final back => backButton(context, back) },
                    // The large title says it to a screen reader.
                    middle: title == null || named == 0
                      ? null
                      : ExcludeSemantics(
                          child: Opacity(
                            opacity: named,
                            child: Text(
                              title!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(context).textTheme.titleMedium!.copyWith(fontSize: 17, fontWeight: FontWeight.w700, letterSpacing: -0.34),
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ]);
          },
        );
      },
    );
  }
}

/// A bar [height] tall that stays at the top of its page, over what scrolls
/// under it; the page starts [start] below its top, which may be up in the
/// bar's place. What's scrolled to (a focused field, say) stops clear of it.
final class _SliverBar extends SingleChildRenderObjectWidget {
  const _SliverBar({required this.start, required this.height, required super.child});
  final double start;
  final double height;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderSliverBar(start, height);

  @override
  void updateRenderObject(BuildContext context, _RenderSliverBar renderObject) => renderObject
    ..start = start
    ..height = height;
}

final class _RenderSliverBar extends RenderSliver with RenderObjectWithChildMixin<RenderBox>, RenderSliverHelpers {
  _RenderSliverBar(this._start, this._height);

  double _start;
  set start(double value) {
    if (value == _start) return;
    _start = value;
    markNeedsLayout();
  }

  double _height;
  set height(double value) {
    if (value == _height) return;
    _height = value;
    markNeedsLayout();
  }

  // As RenderSliverPinnedPersistentHeader, but for what it lays out over.
  @override
  void performLayout() {
    child!.layout(constraints.asBoxConstraints(minExtent: _height, maxExtent: _height));
    final room = math.max(0.0, constraints.remainingPaintExtent - constraints.overlap);
    final paint = math.min(_height, room);
    final layout = (_start - constraints.scrollOffset).clamp(0.0, paint);
    geometry = SliverGeometry(
      scrollExtent: _start,
      // Pulled down past its start, the page leaves the bar where it is.
      paintOrigin: constraints.overlap,
      paintExtent: paint,
      layoutExtent: layout,
      maxPaintExtent: _height,
      maxScrollObstructionExtent: _height,
      cacheExtent: layout > 0 ? -constraints.cacheOrigin + layout : layout,
      hasVisualOverflow: true,
    );
  }

  @override
  double childMainAxisPosition(RenderBox child) => 0;

  @override
  bool hitTestChildren(SliverHitTestResult result, {required double mainAxisPosition, required double crossAxisPosition}) =>
    hitTestBoxChild(BoxHitTestResult.wrap(result), child!, mainAxisPosition: mainAxisPosition, crossAxisPosition: crossAxisPosition);

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) => applyPaintTransformForBoxChild(child as RenderBox, transform);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (geometry!.visible) context.paintChild(child!, offset);
  }

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config.addTagForChildren(RenderViewport.excludeFromScrolling);
  }
}

/// A page pushed onto a section's stack, every one the same way. A phone's
/// or a tablet's slides in as its system's own do, so an edge swipe or
/// Android's back takes it away under the finger. In a window on a computer
/// it fades in where it is: sliding, it would cross the whole window, and the
/// sidebar's glass with it.
Route<void> pageRoute(Widget page) => switch (defaultTargetPlatform) {
  TargetPlatform.iOS || TargetPlatform.android => MaterialPageRoute<void>(
    // What it is, for its address.
    settings: RouteSettings(arguments: page),
    builder: (_) => pageSurface(page),
  ),
  _ => _fadeRoute(page),
};

Route<void> _fadeRoute(Widget page) => PageRouteBuilder<void>(
  settings: RouteSettings(arguments: page),
  pageBuilder: (_, _, _) => pageSurface(page),
  transitionDuration: const Duration(milliseconds: 220),
  reverseTransitionDuration: const Duration(milliseconds: 160),
  transitionsBuilder: (context, animation, _, child) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final curved = CurvedAnimation(parent: animation, curve: brand.easeOutExpo);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween(begin: const Offset(0.03, 0), end: Offset.zero).animate(curved),
        child: child,
      ),
    );
  },
);

/// Takes the page [context] is of off its stack, and any over it stay.
void leavePage(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return;
  route.isCurrent ? Navigator.of(context).pop() : Navigator.of(context).removeRoute(route);
}

/// A page put in place of the one in front, which fades in, as the sidebar's
/// does, and leaves as any page pushed.
final class _SwapRoute extends MaterialPageRoute<void> {
  _SwapRoute(Widget page) : super(settings: RouteSettings(arguments: page), builder: (_) => pageSurface(page));

  bool _in = false;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 220);

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) {
    _in = _in || animation.isCompleted;
    if (_in) return super.buildTransitions(context, animation, secondaryAnimation, child);
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return FadeTransition(opacity: animation.drive(CurveTween(curve: brand.easeOutExpo)), child: child);
  }
}

// Each page is a Material of its own, so its ink (an InkWell's hover, focus
// or pressed highlight) paints with the page. On the Scaffold's Material it
// painted under every section, and a hidden page's stuck highlight showed
// through the others as grey bars. Opaque, so a page sliding or fading in
// covers the one under it instead of showing it through.
Widget pageSurface(Widget page) => Builder(builder: (context) {
  final p = brand.Surface.of(context);
  return brand.bars(p, child: Material(color: p.ground, child: page));
});

/// How far before its arrow a [backButton] starts: laid out this much to the
/// left, its arrow is on the line the page's text starts at.
const backInset = 14.0;

/// The way back from a page pushed onto a section, 44 points tall, by what
/// the page under it is called.
Widget backButton(BuildContext context, String label) => TextButton.icon(
  style: brand.Surface.of(context).button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
    minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
    padding: const WidgetStatePropertyAll(EdgeInsets.only(left: 8, right: 14)),
    backgroundColor: WidgetStateProperty.fromMap({
      WidgetState.hovered: brand.Surface.of(context).held,
      WidgetState.any: const Color(0x00000000),
    }),
  ),
  onPressed: () => Navigator.of(context).maybePop(),
  icon: const GlyphIcon(Glyphs.chevronLeft, size: 20),
  label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
);

const _windowChannel = MethodChannel('listenjar/window');

/// Asks macOS's window (macos/Runner) to move or zoom; elsewhere the system
/// titlebar does it.
void windowCommand(String method) {
  if (defaultTargetPlatform != TargetPlatform.macOS) return;
  unawaited(_windowChannel.invokeMethod<void>(method).catchError((_) {}, test: (e) => e is MissingPluginException));
}

/// Tells [onHeight] its child's height whenever it changes.
final class _OnHeight extends SingleChildRenderObjectWidget {
  const _OnHeight({required this.onHeight, required super.child});
  final ValueChanged<double> onHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderOnHeight(onHeight);

  @override
  void updateRenderObject(BuildContext context, _RenderOnHeight renderObject) => renderObject.onHeight = onHeight;
}

final class _RenderOnHeight extends RenderProxyBox {
  _RenderOnHeight(this.onHeight);
  ValueChanged<double> onHeight;
  double? _told;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (height == _told) return;
    _told = height;
    WidgetsBinding.instance.addPostFrameCallback((_) => onHeight(height));
  }
}
