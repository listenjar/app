// Search, in two modes behind one field, each narrowed to a kind by the
// chips under them once something is typed. Podcasts asks Apple's directory
// (directory.dart) for shows, to look at or follow, or for episodes, to open
// or play; before anything is typed it shows the region's charts. YouTube
// asks YouTube from this device (youtube.dart), for everything or for one
// kind: a video, playlist or channel opens at once to look at and play from,
// a video's play button plays it free as an episode of its own, and
// following a playlist or channel takes a plan. A pasted link says what it is: a podcast feed opens, a YouTube
// link switches to YouTube. Search opens on what it last asked.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show SourceKind;
import 'directory.dart';
import 'follow_note.dart';
import 'free_plan.dart' show startEpisode;
import 'library.dart' show PodcastEpisode;
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'settings_page.dart' show SettingsPane;
import 'shared_links.dart' show OwnPodcast, addVideoToOwnPodcast, followChoices, followYouTube, openApplePodcasts;
import 'plans.dart';
import 'podcasts.dart' show feedUrl;
import 'shell.dart';
import 'show_page.dart';
import 'sync.dart' show PlanLimit;
import 'theme.dart' as brand;
import 'ui.dart';
import 'youtube.dart';
import 'youtube_results.dart';

final _log = Logger('search');

enum _Mode { podcasts, youtube }

final class SearchPage extends StatefulWidget {
  const SearchPage({super.key, required this.request});
  final SearchRequest request;

  @override
  State<SearchPage> createState() => _SearchPageState();
}

final class _SearchPageState extends State<SearchPage> {
  final _field = TextEditingController();
  final _focus = FocusNode();
  final _life = CancellationToken();
  late _Mode _mode;

  /// Podcasts finds episodes, not shows.
  late bool _episodes;

  /// The one kind YouTube finds; null for everything.
  SourceRefKind? _kind;

  CancellationToken? _searching;
  List<DirectoryPodcast>? _charts;
  Object? _chartsError;

  /// What the directory found per query, so typing back to one doesn't ask
  /// again, and why it didn't.
  final _foundShows = <String, List<DirectoryPodcast>>{};
  final _foundEpisodes = <String, List<DirectoryEpisode>>{};
  final _failed = <(String, {bool episodes}), Object>{};

  /// YouTube's side: queries, and pasted links looked up.
  late final _youtube = YouTubeSearch(Services.of(context).youtube)..addListener(_changed);

  /// Something being opened or added: its feed or video link.
  final _busy = <String>{};

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    final library = Services.of(context).library;
    _mode = library.searchesYouTube ? _Mode.youtube : _Mode.podcasts;
    _episodes = library.searchesEpisodes;
    widget.request.addListener(_asked);
    _field.addListener(_typed);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_loadCharts()));
  }

  /// Whether Search is in front; null until it's built, as the app opens.
  bool? _front;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final front = Visibility.of(context);
    if (front && _front == false) _readyYouTube();
    _front = front;
  }

  /// On YouTube's side, gets YouTube ready while they type. Not as the app
  /// opens: that may show Cloudflare's box.
  void _readyYouTube() {
    if (_mode == _Mode.youtube) Services.of(context).youtube.warmUp(wanted: true);
  }

  @override
  void dispose() {
    widget.request.removeListener(_asked);
    _life.cancel();
    _youtube.dispose();
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// The request's [SearchRequest.asked] last taken up; a call that leaves it
  /// be (a second tap on Search) only focuses the field.
  int _seen = 0;

  void _asked() {
    final r = widget.request;
    if (r.asked != _seen) {
      _seen = r.asked;
      if (r.youtube case final youtube?) setState(() => _keepMode(youtube ? _Mode.youtube : _Mode.podcasts));
      // The caret at the end, so typing carries on where another screen's
      // field left off.
      if (r.query case final q?) _field.value = TextEditingValue(text: q, selection: TextSelection.collapsed(offset: q.length));
      unawaited(_search(now: true));
    }
    // After the frame: a page popped off search on the way here would
    // otherwise hand focus back as it goes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // A focused field whose keyboard was put away (Android's back) gets
      // it back; focusing raises it otherwise.
      if (_focus.hasFocus) {
        unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
      } else {
        _focus.requestFocus();
      }
    });
  }

  Future<void> _loadCharts() async {
    if (_charts != null) return;
    if (_chartsError != null) setState(() => _chartsError = null);
    try {
      final charts = await Services.of(context).directory.charts(_life);
      if (mounted) setState(() => _charts = charts);
    } catch (e, stack) {
      if (e is! CancelledException) _log.warning('Loading charts failed', e, stack);
      if (mounted) setState(() => _chartsError = e);
    }
  }

  String get _query => _field.text.trim();
  YouTubeLink? get _youtubeLink => parseYouTubeLink(_query);
  Uri? get _feed => _youtubeLink == null ? feedUrl(_query) : null;

  void _typed() {
    if (_youtubeLink != null) _keepMode(_Mode.youtube);
    setState(() {});
    unawaited(_search());
  }

  void _keepMode(_Mode mode) {
    _mode = mode;
    Services.of(context).library.searchesYouTube = mode == _Mode.youtube;
    _readyYouTube();
  }

  void _setMode(_Mode mode) {
    if (mode == _mode) return;
    setState(() => _keepMode(mode));
    unawaited(_search(now: true));
  }

  void _setEpisodes(bool episodes) {
    if (episodes == _episodes) return;
    setState(() => _episodes = episodes);
    Services.of(context).library.searchesEpisodes = episodes;
    unawaited(_search(now: true));
  }

  void _setKind(SourceRefKind? kind) {
    if (kind == _kind) return;
    setState(() => _kind = kind);
    unawaited(_search(now: true));
  }

  Future<void> _search({bool now = false}) async {
    _searching?.cancel();
    _searching = null;
    final query = _query;
    final episodes = _episodes;
    unawaited(_youtube.ask(_mode == _Mode.youtube && _feed == null ? query : '', kind: _kind, now: now));
    if (_mode == _Mode.youtube || query.isEmpty || _feed != null) return setState(() {});
    if (episodes ? _foundEpisodes.containsKey(query) : _foundShows.containsKey(query)) return setState(() {});
    final asked = (query, episodes: episodes);
    _failed.remove(asked);
    final token = CancellationToken();
    setState(() => _searching = token);
    final directory = Services.of(context).directory;
    try {
      if (!now) await Future<void>.delayed(searchDelay).asCancellable(token);
      final until = _life.merge(token).merge(TimeoutCancellationToken(const Duration(seconds: 30)));
      if (episodes) {
        _foundEpisodes[query] = await directory.searchEpisodes(query, until);
      } else {
        _foundShows[query] = await directory.search(query, until);
      }
    } on CancelledException {
      if (!token.isCancelled) _failed[asked] = 'It took too long.';
    } catch (e, stack) {
      if (!token.isCancelled) {
        _log.warning('Directory search failed', e, stack);
        _failed[asked] = e;
      }
    }
    if (_searching == token && mounted) setState(() => _searching = null);
  }

  // Acting on results.

  Future<void> _run(String key, Future<void> Function() action, String failed, {bool youtube = false}) async {
    if (!_busy.add(key)) return;
    setState(() {});
    try {
      await action();
    } on PlanLimit catch (e) {
      if (mounted) {
        await showPlans(
          context,
          from: e.storageFull ? PlansFrom.storageFull : PlansFrom.follow,
          title: e.storageFull ? 'Your storage is full' : 'Follow playlists and channels',
          cloud: e.storageFull || isPaid(Services.of(context).account.user),
        );
      }
    } catch (e) {
      if (mounted) tell(context, '$failed: $e', error: e, youtube: youtube);
    } finally {
      _busy.remove(key);
      if (mounted) setState(() {});
    }
  }

  Future<void> _openFeed(String url, {bool follow = false}) {
    if (!follow) doneTyping();
    return _run(url, () async {
      if (parseApplePodcastsLink(url) case final apple?) return openApplePodcasts(context, apple, Uri.parse(url), follow: follow);
      final s = Services.of(context);
      final navigator = Navigator.of(context);
      final show = await s.podcasts.open(Uri.parse(url), _life, follow: follow);
      if (!follow && mounted) {
        await navigator.push(pageRoute(ShowPage(podcastId: show.id)));
      } else if (mounted) {
        tellFollowed(context, show);
      }
    }, 'Couldn’t open that podcast');
  }

  /// Opens [found]'s show with the episode over it, or only plays it
  /// ([play]). Either takes the show's feed, which may no longer list it;
  /// neither follows the show.
  Future<void> _openEpisode(DirectoryEpisode found, {bool play = false}) async {
    doneTyping();
    await _run('${found.id}', () async {
      final s = Services.of(context);
      final navigator = Navigator.of(context);
      final root = Navigator.of(context, rootNavigator: true);
      final known = s.library.podcastByUrl(found.feedUrl) != null;
      final show = await s.podcasts.open(Uri.parse(found.feedUrl), _life);
      var episode = s.library.episodeIn(show.id, guid: found.guid, audioUrl: found.audioUrl);
      if (episode == null && known) {
        // Newer than the show's last refresh.
        await s.podcasts.refresh(show);
        episode = s.library.episodeIn(show.id, guid: found.guid, audioUrl: found.audioUrl);
      }
      if (!mounted) return;
      if (play && episode != null) {
        await startEpisode(context, episode);
        return;
      }
      unawaited(navigator.push(pageRoute(ShowPage(podcastId: show.id))));
      if (episode == null) return tell(context, 'Couldn’t find that episode in “${show.title}”.');
      // Over the show page, once it's pushed.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (root.mounted) unawaited(showEpisode(root.context, episode!));
      });
    }, 'Couldn’t open that episode');
  }

  Future<void> _playVideo(YouTubeLink link, {SearchResult? result, bool keep = false}) => _run(link.url, () async {
    final s = Services.of(context);
    final episode = await s.podcasts.youtubeVideo(link, _life, found: result, follow: keep);
    if (keep) {
      if (mounted) tell(context, 'Added “${episode.title}” to your library.');
    } else {
      await s.player.playEpisode(episode);
    }
  }, 'Couldn’t play that video', youtube: true);

  /// Playlists and channels take a plan; they stream here at once, and
  /// [inCloud] they upload too.
  Future<void> _follow(String url, String title, {SearchResult? found, bool inCloud = false}) async {
    final link = parseYouTubeLink(url);
    if (link == null) return;
    await _run(url, () => followYouTube(context, link, '“$title”', found: found, inCloud: inCloud), 'Couldn’t follow that', youtube: true);
  }

  /// Opens a video, playlist or channel to look at, at once with what search
  /// [found] of it.
  void _openYouTube(YouTubeLink link, {SearchResult? found}) {
    doneTyping();
    unawaited(Navigator.of(context).push(pageRoute(youtubePage(context, link, found: found))));
  }

  /// Adds the video to [own], a podcast of the listener's own, or to a new
  /// one they make. Signed out or on Free, says what that takes instead.
  Future<void> _addToPodcast(YouTubeLink link, OwnPodcast? own, {String? title}) async {
    await _run(link.url, () => addVideoToOwnPodcast(context, link.url, own, title: title), 'Couldn’t add that video', youtube: true);
  }

  // Building.

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([s.library, s.account, s.feeds]),
      builder: (context, _) => PageBody(children: [
        pageTitle(context, 'Search'),
        const SizedBox(height: 12),
        _searchField(context),
        const SizedBox(height: 12),
        _modes(context),
        if (_query.isEmpty || _youtubeLink != null || _feed != null)
          const SizedBox(height: 24)
        else
          Padding(padding: const EdgeInsets.only(top: 4, bottom: 8), child: _kinds()),
        ..._results(context),
      ]),
    );
  }

  Widget _searchField(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final focused = _focus.hasFocus;
    return ListenableBuilder(
      listenable: _focus,
      builder: (context, _) => AnimatedContainer(
        duration: brand.quick,
        curve: brand.easeOutExpo,
        height: 52,
        padding: const EdgeInsets.only(left: 16, right: 6),
        decoration: BoxDecoration(
          color: _focus.hasFocus ? (p.onInk ? p.held : p.panel) : (p.onInk ? p.well : const Color(0xFFEFEDE8)),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: _focus.hasFocus ? p.link.withValues(alpha: 0.6) : p.line, width: _focus.hasFocus ? 1.5 : 1),
          boxShadow: _focus.hasFocus && !p.onInk ? const [BoxShadow(color: Color(0x1F5165EE), offset: Offset(0, 6), blurRadius: 18, spreadRadius: -6)] : null,
        ),
        child: Row(children: [
          SizedBox.square(
            dimension: 20,
            child: _searching != null || _youtube.busy
              ? Padding(padding: const EdgeInsets.all(2), child: CircularProgressIndicator(strokeWidth: 2, color: p.link))
              : GlyphIcon(
                  _youtubeLink != null || _feed != null ? Glyphs.link : Glyphs.search,
                  size: 20,
                  color: focused ? p.link : p.fgSoft,
                ),
          ),
          const SizedBox(width: 12),
          Expanded(
            // The field is a node of its own. Merged with the page's words,
            // it was made anew as they changed with what's typed, and in a
            // browser with semantics on that put a new, empty box in its
            // place at every key: nothing typed stayed.
            child: Semantics(
              container: true,
              child: TextField(
                controller: _field,
                focusNode: _focus,
                textInputAction: TextInputAction.search,
                onSubmitted: (_) => unawaited(_search(now: true)),
                style: text.bodyLarge!.copyWith(height: 1.2),
                cursorColor: p.link,
                decoration: InputDecoration(
                  isCollapsed: true,
                  border: InputBorder.none,
                  hintText: _mode == _Mode.podcasts ? 'Shows, episodes, or an RSS link' : 'Videos, channels, playlists, or a YouTube link',
                  hintStyle: text.bodyLarge!.copyWith(color: p.fgSoft, height: 1.2),
                ),
              ),
            ),
          ),
          if (_field.text.isNotEmpty)
            IconButton(
              tooltip: 'Clear',
              onPressed: () {
                _field.clear();
                _focus.requestFocus();
              },
              icon: GlyphIcon(Glyphs.close, size: 20, color: p.fgSoft),
            ),
        ]),
      ),
    );
  }

  Widget _kinds() => switch (_mode) {
    _Mode.podcasts => _KindChips(
      labels: const ['Shows', 'Episodes'],
      chosen: _episodes ? 1 : 0,
      onChanged: (i) => _setEpisodes(i == 1),
    ),
    _Mode.youtube => _KindChips(
      labels: [for (final kind in _youtubeKinds) _kindName(kind)],
      chosen: _youtubeKinds.indexOf(_kind),
      onChanged: (i) => _setKind(_youtubeKinds[i]),
    ),
  };

  Widget _modes(BuildContext context) => _SourceSwitch(youtube: _mode == _Mode.youtube, onChanged: (youtube) => _setMode(youtube ? _Mode.youtube : _Mode.podcasts));

  List<Widget> _results(BuildContext context) {
    if (_youtubeLink case final link?) {
      // Should YouTube not say, the link still plays or follows as it is.
      if (_youtube.error case final error?) {
        return [
          if (wantsApp(error, youtube: true)) ...[
            problem(context, '', error: error, youtube: true),
            const SizedBox(height: 12),
          ],
          _linkCard(context, link),
        ];
      }
      return switch (_youtube.results) {
        final found? => [rowsPanel([for (final r in found) _youtubeRow(context, r)])],
        null => const [ResultsSkeleton(rows: 1)],
      };
    }
    if (_feed case final url?) return [_feedCard(context, url)];
    if (_query.isEmpty) return _mode == _Mode.podcasts ? _chartsList(context) : [_youtubeIntro(context)];
    if (_mode == _Mode.youtube) {
      if (_youtube.error case final error?) return [_couldNot('Couldn’t search YouTube.', error, youtube: true)];
      return switch (_youtube.results) {
        null => const [ResultsSkeleton()],
        [] when _kind == null => [_nothing('Nothing found on YouTube for “$_query”.')],
        [] => [_nothing('No ${_kindName(_kind).toLowerCase()} found on YouTube for “$_query”.', instead: 'Show everything', onInstead: () => _setKind(null))],
        final found => [rowsPanel([for (final r in found) _youtubeRow(context, r)])],
      };
    }
    if (_failed[(_query, episodes: _episodes)] case final error?) return [_couldNot('Couldn’t reach Apple’s podcast directory.', error)];
    final rows = _episodes
      ? _foundEpisodes[_query]?.map((e) => _episodeRow(context, e)).toList()
      : _foundShows[_query]?.map((p) => _podcastRow(context, p)).toList();
    return switch (rows) {
      null => const [ResultsSkeleton()],
      [] => [
        _nothing(
          'No ${_episodes ? 'episodes' : 'shows'} found for “$_query”.',
          instead: _episodes ? 'Search shows' : 'Search episodes',
          onInstead: () => _setEpisodes(!_episodes),
        ),
      ],
      _ => [rowsPanel(rows)],
    };
  }

  /// Nothing of the kind asked for, and another to ask for [instead].
  Widget _nothing(String what, {String? instead, VoidCallback? onInstead}) {
    final p = brand.Surface.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(what, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fgSoft)),
        if (instead != null) ...[
          const SizedBox(height: 16),
          TextButton(style: _plainButton(p), onPressed: onInstead, child: Text(instead)),
        ],
      ],
    );
  }

  Widget _couldNot(String what, Object error, {bool youtube = false}) =>
    problem(context, what, error: error, youtube: youtube, retry: () => unawaited(_search(now: true)));

  List<Widget> _chartsList(BuildContext context) {
    final charts = _charts;
    return [
      sectionHeading(context, 'Top podcasts', top: 0),
      if (charts == null && _chartsError == null)
        const ResultsSkeleton()
      else if (_chartsError != null)
        problem(context, 'Couldn’t load the charts. Search still works.', error: _chartsError, retry: () => unawaited(_loadCharts()))
      else if (charts!.isNotEmpty)
        rowsPanel([for (final p in charts.take(30)) _podcastRow(context, p)]),
    ];
  }

  /// A show the directory found, as a channel or a playlist is on YouTube's
  /// side: its cover, who makes it and how much there is, and Follow.
  Widget _podcastRow(BuildContext context, DirectoryPodcast p) {
    final library = Services.of(context).library;
    final known = library.podcastByUrl(p.feedUrl);
    final following = known?.followed ?? false;
    final busy = _busy.contains(p.feedUrl);
    return LayoutBuilder(builder: (context, box) => ResultRow(
      onTap: () => unawaited(_openFeed(p.feedUrl)),
      leading: Artwork(url: p.artworkUrl, title: p.title, size: 60),
      title: p.title,
      subtitle: [
        if (p.author.isNotEmpty) p.author,
        if (p.episodeCount case final n? when n > 0) '$n episodes',
      ].join(' · '),
      trailing: busy
        ? const ResultSpinner()
        : _followLook(
            following: following,
            compact: box.maxWidth < compactRow,
            onPressed: following ? () => Navigation.of(context).openShow(known!.id) : () => unawaited(_openFeed(p.feedUrl, follow: true)),
          ),
    ));
  }

  /// An episode the directory found: it opens over its show, and plays from
  /// here, as the same button every episode has once it's in the library.
  Widget _episodeRow(BuildContext context, DirectoryEpisode found) {
    final library = Services.of(context).library;
    final show = library.podcastByUrl(found.feedUrl);
    final episode = show == null ? null : library.episodeIn(show.id, guid: found.guid, audioUrl: found.audioUrl);
    final about = episode != null
      ? episodeMeta(episode)
      : [
          if (found.publishedAt case final at?) spokenDate(at),
          if (found.duration case final d?) spokenDuration(d),
        ].join(' · ');
    return LayoutBuilder(builder: (context, box) {
      // Narrow, a long show's name would leave no room for when and how long.
      final compact = box.maxWidth < compactRow;
      return ResultRow(
        onTap: () => unawaited(_openEpisode(found)),
        leading: Artwork(url: found.artworkUrl, title: found.show, size: 60),
        title: found.title,
        subtitle: compact ? found.show : [found.show, about].where((part) => part.isNotEmpty).join(' · '),
        details: compact ? about : '',
        trailing: _busy.contains('${found.id}')
          ? const ResultSpinner()
          : episode != null
            ? PlayButton(episode: episode)
            : _playButton(() => unawaited(_openEpisode(found, play: true))),
      );
    });
  }

  Widget _youtubeRow(BuildContext context, SearchResult r) {
    final link = parseYouTubeLink(r.url);
    final busy = _busy.contains(link?.url ?? r.url);
    final episode = videoEpisode(context, link);
    final kind = switch (r.kind) {
      SourceRefKind.video => null,
      SourceRefKind.playlist => r.podcast ? 'Podcast' : 'Playlist',
      SourceRefKind.channel => 'Channel',
    };
    return LayoutBuilder(builder: (context, box) {
      // Narrow, only icons stay beside the title, so it keeps room for two
      // lines.
      final compact = box.maxWidth < compactRow;
      final video = r.kind == SourceRefKind.video;
      // A video reads as an episode does: whose, when, and how long.
      final about = switch ((episode, r.live)) {
        (final e?, _) => episodeMeta(e),
        (_, LiveState.live) => 'Live now',
        (_, LiveState.upcoming) => 'Upcoming',
        _ => [
          if (r.publishedAt case final at?) spokenDate(at)
          else if (r.published case final at?) spokenRoughDate(at),
          if (r.length case final d?) spokenDuration(d),
        ].join(' · '),
      };
      return ResultRow(
        onTap: link == null ? null : () => _openYouTube(link, found: r),
        leading: ResultThumbnail(result: r, width: 60, square: true, episode: episode),
        title: r.title,
        subtitle: video
          ? compact ? r.channel ?? '' : [?r.channel, about].where((part) => part.isNotEmpty).join(' · ')
          : [
              if (_kind == null || _youtubeLink != null || r.podcast) ?kind,
              ...r.details,
              if (r.kind == SourceRefKind.playlist) ?r.badge,
            ].join(' · '),
        details: video && compact ? about : '',
        trailing: busy || link == null
          ? (busy ? const ResultSpinner() : null)
          : video
            ? _videoPlay(link, r, episode)
            : _followButton(context, r.url, r.title, found: r, compact: compact),
        menu: video && link != null && !busy ? _videoMenu(context, link, r, episode) : null,
      );
    });
  }

  /// Add and play. Add keeps the video in the Library, or puts it in a
  /// podcast of the listener's own. Once the video is an
  /// episode, play is the same button every episode has: it pauses while
  /// this one plays and resumes it.
  Widget _videoActions(BuildContext context, YouTubeLink link, SearchResult? r, PodcastEpisode? episode) {
    final p = brand.Surface.of(context);
    final kept = _kept(context, episode);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Dropdown(
        align: MenuAlign.end,
        items: _videoMenu(context, link, r, episode),
        builder: (context, menu) => IconButton(
          tooltip: 'Add to Library or a podcast',
          onPressed: menu.toggle,
          icon: GlyphIcon(kept ? Glyphs.saved : Glyphs.save, color: kept ? p.link : p.fgSoft),
        ),
      ),
      const SizedBox(width: 4),
      ?_videoPlay(link, r, episode),
    ]);
  }

  /// Whether the video, as [episode], is kept in the Library.
  bool _kept(BuildContext context, PodcastEpisode? episode) =>
    episode != null && (Services.of(context).library.podcast(episode.podcastId)?.followed ?? false);

  /// Where the video can be kept: a row's long press, the card's add button.
  List<Widget> _videoMenu(BuildContext context, YouTubeLink link, SearchResult? r, PodcastEpisode? episode) => addVideoMenu(
    context,
    kept: _kept(context, episode),
    keep: () => unawaited(_playVideo(link, result: r, keep: true)),
    add: (own) => unawaited(_addToPodcast(link, own, title: r?.title)),
  );

  /// Play, as an episode's row has it; nothing for what can't play yet.
  Widget? _videoPlay(YouTubeLink link, SearchResult? r, PodcastEpisode? episode) => switch ((r?.live, episode)) {
    (_?, _) => null,
    (_, final e?) => PlayButton(episode: e),
    _ => _playButton(() {
      doneTyping();
      unawaited(_playVideo(link, result: r));
    }),
  };

  /// Plays what isn't in the library yet, drawn as [PlayButton] is.
  Widget _playButton(VoidCallback onPressed) {
    final p = brand.Surface.of(context);
    return SizedBox.square(
      dimension: 40,
      child: IconButton(
        tooltip: 'Play',
        padding: EdgeInsets.zero,
        style: p.play,
        onPressed: onPressed,
        icon: const GlyphIcon(Glyphs.play, size: 22),
      ),
    );
  }

  /// Follow: it lists here at once. On a plan with the Cloud, a menu asks
  /// whether it goes in the Cloud too. Without a plan, says what following
  /// takes. Followed already, it opens the show.
  Widget _followButton(BuildContext context, String url, String title, {SearchResult? found, bool compact = false}) {
    final s = Services.of(context);
    final known = s.library.podcastBySource(url);
    final following = known != null && known.followed;
    Widget button(VoidCallback press) => _followLook(following: following, onPressed: press, compact: compact);
    if (following) return button(() => Navigation.of(context).openShow(known.id));
    if (!hasCloud(s.account.user)) return button(() => unawaited(_follow(url, title, found: found)));
    return Dropdown(
      align: MenuAlign.end,
      items: followChoices(({required inCloud}) => unawaited(_follow(url, title, found: found, inCloud: inCloud))),
      builder: (context, menu) => button(menu.toggle),
    );
  }

  /// Follow as every row has it, a show from the directory or a channel or
  /// playlist from YouTube: a + that turns to a check, with its word beside
  /// it where there's room.
  Widget _followLook({required bool following, required VoidCallback onPressed, required bool compact}) {
    final p = brand.Surface.of(context);
    final label = following ? 'Following' : 'Follow';
    final icon = following ? Glyphs.check : Glyphs.plus;
    return compact
      ? IconButton(
          tooltip: label,
          onPressed: onPressed,
          icon: GlyphIcon(icon, color: following ? p.link : p.fgSoft),
        )
      : TextButton.icon(
          style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
          onPressed: onPressed,
          icon: GlyphIcon(icon, size: 18),
          label: Text(label),
        );
  }

  Widget _linkCard(BuildContext context, YouTubeLink link) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final video = link.kind == SourceKind.video;
    return brand.panel(
      padding: 24,
      child: Row(children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(14)),
          child: Center(child: YouTubeMark(size: 24, color: p.link)),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(kindLabel(link.kind), style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              video
                ? 'Plays here as an episode of its own. Free, on this device.'
                : hasCloud(Services.of(context).account.user)
                  ? 'Open it to listen here, or follow it, with an RSS feed for any podcast app if you like.'
                  : 'Open it to listen. Its videos stream from YouTube.',
              style: text.bodySmall!.copyWith(color: p.fgSoft),
            ),
          ]),
        ),
        const SizedBox(width: 12),
        if (_busy.contains(link.url))
          const ResultSpinner()
        else if (video) ...[
          _videoActions(context, link, null, videoEpisode(context, link)),
          const SizedBox(width: 8),
          TextButton(style: p.button(brand.Tone.quiet, brand.ButtonSize.sm), onPressed: () => _openYouTube(link), child: const Text('Open')),
        ] else ...[
          TextButton(style: p.button(brand.Tone.quiet, brand.ButtonSize.sm), onPressed: () => _openYouTube(link), child: const Text('Open')),
          const SizedBox(width: 8),
          _followButton(context, link.url, kindLabel(link.kind)),
        ],
      ]),
    );
  }

  Widget _feedCard(BuildContext context, Uri url) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final apple = parseApplePodcastsLink('$url') != null;
    return brand.panel(
      padding: 24,
      child: Row(children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(14)),
          child: GlyphIcon(apple ? Glyphs.podcast : Glyphs.feed, color: p.link),
        ),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(apple ? 'Apple Podcasts link' : 'Podcast RSS feed', style: text.titleMedium),
            const SizedBox(height: 4),
            Text('$url', maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall!.copyWith(color: p.fgSoft)),
          ]),
        ),
        const SizedBox(width: 12),
        if (_busy.contains('$url'))
          const ResultSpinner()
        else ...[
          TextButton(style: p.button(brand.Tone.quiet, brand.ButtonSize.sm), onPressed: () => unawaited(_openFeed('$url')), child: const Text('Open')),
          const SizedBox(width: 8),
          brand.accentShadow(
            enabled: true,
            child: TextButton(
              style: p.button(brand.Tone.accent, brand.ButtonSize.sm),
              onPressed: () => unawaited(_openFeed('$url', follow: true)),
              child: const Text('Follow'),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _youtubeIntro(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final signedIn = Services.of(context).account.user != null;
    return brand.panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('YouTube, as podcasts', style: text.titleLarge),
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Text(
            'Search YouTube or paste a link. Any video plays here as an episode, free, straight from YouTube to this device. '
            'Following a playlist or a channel makes it a show here with Local YouTube, and an RSS feed for any podcast app with Listenjar RSS.',
            style: text.bodyMedium!.copyWith(color: p.fgSoft),
          ),
        ),
        if (!signedIn) ...[
          const SizedBox(height: 20),
          TextButton.icon(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: () => Navigation.of(context).openSettings(SettingsPane.account),
            icon: const GlyphIcon(Glyphs.feed, size: 18),
            label: const Text('About Listenjar RSS'),
          ),
        ],
      ]),
    );
  }
}

/// What YouTube can be asked for, as the chips list it.
const _youtubeKinds = [null, SourceRefKind.video, SourceRefKind.channel, SourceRefKind.playlist];

String _kindName(SourceRefKind? kind) => switch (kind) {
  null => 'All',
  SourceRefKind.video => 'Videos',
  SourceRefKind.channel => 'Channels',
  SourceRefKind.playlist => 'Playlists',
};

/// A quiet button on the page's own paper: white, as a panel is.
ButtonStyle _plainButton(brand.Palette p) => p.button(brand.Tone.quiet, brand.ButtonSize.sm).copyWith(
  backgroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: p.held, WidgetState.any: p.panel}),
);

/// The kinds a source can be asked for, one at a time: quieter than
/// [_SourceSwitch], which they sit under. Scrolls sideways where they don't
/// fit.
final class _KindChips extends StatelessWidget {
  const _KindChips({required this.labels, required this.chosen, required this.onChanged});
  final List<String> labels;
  final int chosen;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      // Focus rings reach past it.
      clipBehavior: Clip.none,
      child: Row(children: [
        for (final (i, label) in labels.indexed) ...[
          if (i > 0) const SizedBox(width: 6),
          Semantics(
            selected: i == chosen,
            child: TextButton(
              onPressed: () => onChanged(i),
              style: ButtonStyle(
                // 34px to look at, 48px to press; as wide as that too, so the first
                // stands at the page's edge.
                minimumSize: const WidgetStatePropertyAll(Size(48, 34)),
                tapTargetSize: MaterialTapTargetSize.padded,
                visualDensity: VisualDensity.standard,
                padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14)),
                animationDuration: brand.quick,
                backgroundColor: i == chosen
                  ? WidgetStatePropertyAll(p.tint)
                  : WidgetStateProperty.fromMap({WidgetState.hovered: p.held, WidgetState.any: p.well}),
                overlayColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
                foregroundColor: i == chosen
                  ? WidgetStatePropertyAll(p.onTint)
                  : WidgetStateProperty.fromMap({WidgetState.hovered: p.fg, WidgetState.any: p.fgSoft}),
                textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14)),
                shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(
                  side: states.contains(WidgetState.focused)
                    ? brand.focusSide
                    : i == chosen
                      ? brand.focusSideOff
                      : BorderSide(color: p.line),
                )),
              ),
              child: Text(label),
            ),
          ),
        ],
      ]),
    );
  }
}

/// The two places search asks, as one control: a track with the chosen
/// source held on a thumb that slides between them: white on paper, a lighter
/// wash on ink.
final class _SourceSwitch extends StatelessWidget {
  const _SourceSwitch({required this.youtube, required this.onChanged});
  final bool youtube;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final still = MediaQuery.disableAnimationsOf(context);
    Widget segment(bool isYouTube, String label) {
      final on = youtube == isYouTube;
      final color = on ? p.fg : p.fgSoft;
      return Semantics(
        selected: on,
        child: TextButton(
          onPressed: () => onChanged(isYouTube),
          style: ButtonStyle(
            minimumSize: const WidgetStatePropertyAll(Size(0, 36)),
            padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 16)),
            backgroundColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
            overlayColor: const WidgetStatePropertyAll(Color(0x00FFFFFF)),
            foregroundColor: WidgetStateProperty.fromMap({WidgetState.hovered: p.fg, WidgetState.any: color}),
            textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelLarge!.copyWith(fontSize: 14)),
            shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff)),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            AnimatedSwitcher(
              duration: still ? Duration.zero : brand.quick,
              child: isYouTube
                ? YouTubeMark(key: ValueKey(on), size: 18, color: on ? p.link : p.fgSoft)
                : GlyphIcon(Glyphs.podcast, key: ValueKey(on), size: 18, color: on ? p.link : p.fgSoft),
            ),
            const SizedBox(width: 8),
            Text(label),
          ]),
        ),
      );
    }

    return Align(
      alignment: Alignment.centerLeft,
      child: DecoratedBox(
        decoration: BoxDecoration(color: p.onInk ? p.well : p.held, borderRadius: BorderRadius.circular(999)),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: IntrinsicWidth(
            child: Stack(children: [
              Positioned.fill(
                child: AnimatedAlign(
                  duration: still ? Duration.zero : const Duration(milliseconds: 300),
                  curve: brand.easeOutExpo,
                  alignment: youtube ? Alignment.centerRight : Alignment.centerLeft,
                  child: FractionallySizedBox(
                    widthFactor: 0.5,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: p.onInk ? p.press : p.sheet,
                        borderRadius: BorderRadius.circular(999),
                        boxShadow: p.onInk ? null : const [BoxShadow(color: Color(0x1F171A38), offset: Offset(0, 2), blurRadius: 6, spreadRadius: -1)],
                      ),
                    ),
                  ),
                ),
              ),
              Row(children: [
                Expanded(child: segment(false, 'Podcasts')),
                Expanded(child: segment(true, 'YouTube')),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
