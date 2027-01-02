// The player's shared pieces, in the app's design language (theme.dart,
// DESIGN.md at the monorepo root): show artwork, the episode row every list
// uses, its play and download buttons and menu, the episode sheet with show
// notes, and how times and dates read. Screens are in shell.dart and the
// files it names.
import 'dart:async';
import 'dart:io' hide Platform;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart' show RenderObject, RenderParagraph;
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'addresses.dart' show sharedEpisodeAddress;
import 'analytics.dart';
import 'backend_sync.dart';
import 'card_share_native.dart' if (dart.library.js_interop) 'card_share_web.dart';
import 'config.dart';
import 'directory.dart';
import 'downloads.dart';
import 'feeds.dart';
import 'free_plan.dart';
import 'human_check.dart';
import 'keys.dart' show listenerTypes;
import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'net_image.dart';
import 'player.dart';
import 'settings_page.dart' show SettingsPane;
import 'share_sheet.dart' show showShareSheet;
import 'shared_links.dart' show openChannelOf, openShowPage, openWebLink;
import 'podcasts.dart';
import 'stored_audio.dart';
import 'theme.dart' as brand;
import 'transcripts.dart';
import 'watch.dart';
import 'youtube.dart';
import 'youtube_account.dart' show YouTubeSignedIn;
import 'youtube_sign_in.dart';

final _log = Logger('ui');

/// Everything the screens use, made once in main.dart.
final class Services extends InheritedWidget {
  const Services({
    super.key,
    required this.youtube,
    required this.account,
    required this.feeds,
    required this.sync,
    required this.library,
    required this.podcasts,
    required this.player,
    required this.watch,
    required this.downloads,
    required this.directory,
    required this.analytics,
    required this.stored,
    required this.transcripts,
    required super.child,
  });

  final YouTubeService youtube;
  final Account account;
  final Feeds feeds;
  final BackendSync sync;
  final Library library;
  final Podcasts podcasts;
  final Player player;
  final Watch watch;
  final Downloads downloads;
  final PodcastDirectory directory;
  final Analytics analytics;
  final StoredAudioLookup stored;
  final Transcripts transcripts;

  static Services of(BuildContext context) => context.getInheritedWidgetOfExactType<Services>()!;

  @override
  bool updateShouldNotify(Services old) => false;
}

/// How the shell moves between screens, for anything inside the app,
/// dialogs and sheets included: they sit above the shell, so the shell
/// registers itself here (shell.dart) and this sits above the app.
final class Navigation {
  Navigation();
  NavigationTarget? target;

  /// The episode whose sheet is open, by id: its address is the window's
  /// (shell.dart).
  final episode = ValueNotifier<int?>(null);

  void openShow(int podcastId) => target?.openShow(podcastId);
  void openYouTube(YouTubeLink link, {Duration? startAt}) => target?.openYouTube(link, startAt: startAt);
  void openNowPlaying() => target?.openNowPlaying();
  void openUpNext() => target?.openUpNext();
  void openSearch({String? query, bool? youtube}) =>
    target?.openSearch(query: query, youtube: youtube);
  void openFeed(String feedId) => target?.openFeed(feedId);
  void openSettings([SettingsPane? pane]) => target?.openSettings(pane);
  void openPlans({String? title}) => target?.openPlans(title: title);
  void openNewPodcast() => target?.openNewPodcast();
  void openSection(String path) => target?.openSection(path);

  static Navigation of(BuildContext context) => context.getInheritedWidgetOfExactType<NavigationScope>()!.navigation;
}

abstract interface class NavigationTarget {
  void openShow(int podcastId);

  /// A YouTube playlist or channel, followed or to look at.
  void openYouTube(YouTubeLink link, {Duration? startAt});
  void openNowPlaying();

  /// Up Next: its tab in Now Playing, or its list with nothing loaded.
  void openUpNext();

  /// Search, asking [query] if so, of YouTube or the podcast directory as
  /// [youtube] says; null for the one it last asked.
  void openSearch({String? query, bool? youtube});

  /// A Listenjar feed of the listener's, in the Library.
  void openFeed(String feedId);

  /// Settings, on [pane]'s page if one (settings_page.dart).
  void openSettings([SettingsPane? pane]);

  /// The plans sheet (plans.dart), titled [title] or its default.
  void openPlans({String? title});

  /// Making a podcast of the listener's own (cloud.dart's createPodcast).
  void openNewPodcast();

  /// The section at [path], one of the app's addresses (links.dart), or Up
  /// Next at its own; Listen Now for a path that's none.
  void openSection(String path);
}

final class NavigationScope extends InheritedWidget {
  const NavigationScope({super.key, required this.navigation, required super.child});
  final Navigation navigation;
  @override
  bool updateShouldNotify(NavigationScope old) => false;
}

// Reading times and dates.

/// `1 h 12 min`, `42 min`, `50 s`.
String spokenDuration(Duration d) {
  if (d.inMinutes < 1) return '${d.inSeconds} s';
  final h = d.inHours;
  final m = d.inMinutes % 60;
  return h == 0 ? '$m min' : (m == 0 ? '$h h' : '$h h $m min');
}

/// `1:02:03`, `4:05`: a clock for scrubbers.
String clock(Duration d) {
  final s = d.inSeconds.abs();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = (s % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$sec' : '$m:$sec';
}

const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _dayNames = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// Today, Yesterday, Tuesday, Nov 3, Nov 3, 2024.
String spokenDate(DateTime when) {
  final at = when.toLocal();
  final now = DateTime.now();
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(at.year, at.month, at.day)).inDays;
  if (days == 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days == -1) return 'Tomorrow';
  if (days > 1 && days < 7) return _dayNames[at.weekday - 1];
  final day = '${_monthNames[at.month - 1]} ${at.day}';
  return at.year == now.year ? day : '$day, ${at.year}';
}

/// Monday, Jan 4: a day to come, so its weekday helps.
String spokenDay(DateTime when) {
  final at = when.toLocal();
  return '${_dayNames[at.weekday - 1]}, ${_monthNames[at.month - 1]} ${at.day}';
}

/// When [e] came out: its date as a feed's are said ([spokenDate]), or, when
/// a YouTube listing said only how long ago, that: 4 days ago, 2 weeks ago,
/// 10 months ago, 2 years ago.
String spokenPublished(PodcastEpisode e) => switch ((e.publishedAt, e.publishedWithin)) {
  (final at?, null) => spokenDate(at),
  (final at?, _) => spokenAge(DateTime.now().difference(at)),
  _ => '',
};

/// When a YouTube listing's [RoughDate] says a video came out.
String spokenRoughDate(RoughDate published) =>
  saysTheDay(published) ? spokenDate(published.at) : spokenAge(DateTime.now().difference(published.at));

/// How long ago, as YouTube rounds it down: days to two weeks, weeks to a
/// month, months to a year, then years.
String spokenAge(Duration age) {
  final days = age.inHours / 24;
  String ago(int n, String unit) => '$n $unit${n == 1 ? '' : 's'} ago';
  if (days < 1) return 'Today';
  if (days < 14) return ago(days.floor(), 'day');
  if (days < 30) return ago(days ~/ 7, 'week');
  if (days < 365) return ago((days / 30.44).floor().clamp(1, 11), 'month');
  return ago((days / 365.25).floor(), 'year');
}

/// Today at 6:00 PM, Dec 3 at 9:30 AM.
String spokenStart(DateTime when) {
  final at = when.toLocal();
  final hour = at.hour % 12 == 0 ? 12 : at.hour % 12;
  return '${spokenDate(when)} at $hour:${at.minute.toString().padLeft(2, '0')} ${at.hour < 12 ? 'AM' : 'PM'}';
}

/// What a row says under an episode's title: when, and how long or how much
/// is left, from [place] if given, else where the listener left it.
String episodeMeta(PodcastEpisode e, {bool withShow = false, bool withLength = true, Duration? place}) => [
  if (withShow) e.from,
  if (e.live case final live?)
    switch ((live, e.startsAt)) {
      (LiveState.live, _) => 'Live now',
      (LiveState.upcoming, final at?) when at.isAfter(DateTime.now()) => 'Starts ${spokenStart(at)}',
      _ => 'Upcoming',
    }
  else if (e.publishedAt != null) spokenPublished(e),
  if (e.live != null || !withLength) ...[]
  else if (e.duration case final d?)
    switch (place ?? e.position) {
      final at when at > Duration.zero && !e.played => '${spokenDuration(d - at)} left',
      _ => spokenDuration(d),
    },
].join(' · ');

/// Builds with the listener's place in [episode]: where the player is while
/// it's loaded, so it moves as it plays, else where they left it.
final class PlaceBuilder extends StatelessWidget {
  const PlaceBuilder({super.key, required this.episode, required this.builder});
  final PodcastEpisode episode;
  final Widget Function(BuildContext context, Duration place) builder;

  @override
  Widget build(BuildContext context) {
    final player = Services.of(context).player;
    final active = TickerMode.valuesOf(context).enabled;
    return ListenableBuilder(
      listenable: player,
      // Until its sound is loaded the player's position is another's, or none.
      builder: (context, _) => player.prepared && player.holds(episode)
        ? StreamBuilder<Duration>(
            stream: active ? player.positionStream : null,
            builder: (context, _) => builder(context, player.position),
          )
        : builder(context, episode.position),
    );
  }
}

// Artwork.

/// A show's square cover, rounded by size (DESIGN.md "Shapes"): the cover
/// when there is one, else the show's initial on the authored violet.
final class Artwork extends StatelessWidget {
  const Artwork({super.key, required this.url, this.fallbackUrl, required this.title, required this.size, this.height, this.radius});
  final String? url;

  /// Shown when [url] fails to load, before the lettered square.
  final String? fallbackUrl;
  final String title;

  /// The width, and the height unless [height] says otherwise.
  final double size;
  final double? height;
  final double? radius;

  @override
  Widget build(BuildContext context) {
    final r = radius ?? (size * 0.16).clamp(8.0, 24.0);
    final fallback = Container(
      alignment: Alignment.center,
      color: const Color(0xFF6A55F0),
      child: Text(
        title.trim().isEmpty ? '?' : title.trim().characters.first.toUpperCase(),
        style: TextStyle(color: brand.white, fontWeight: FontWeight.w700, fontSize: size * 0.42, height: 1),
      ),
    );
    final cacheWidth = (size * MediaQuery.devicePixelRatioOf(context)).round();
    Widget loading(BuildContext _, Widget child, int? frame, bool sync) => sync || frame != null
      ? child
      : ColoredBox(color: brand.Surface.of(context).track);
    Widget picture(String? url, Widget otherwise) => switch (url) {
      // A podcast of the listener's own on this device keeps its artwork
      // beside the library.
      final url? when url.startsWith('file:') => Image.file(
        File.fromUri(Uri.parse(url)),
        fit: BoxFit.cover,
        cacheWidth: cacheWidth,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => otherwise,
        frameBuilder: loading,
      ),
      final url? when url.isNotEmpty => Image(
        image: netImage(url, cacheWidth: cacheWidth),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => otherwise,
        frameBuilder: loading,
      ),
      _ => otherwise,
    };
    return Semantics(
      excludeSemantics: true,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(r),
        child: SizedBox(
          width: size,
          height: height ?? size,
          child: picture(url, picture(fallbackUrl, fallback)),
        ),
      ),
    );
  }
}

/// YouTube as a source, drawn in the app's own colour rather than
/// YouTube's red: a rounded screen with a play triangle cut out of it. [size]
/// is its width, as an [Icon]'s is; it takes the icon colour unless given one.
final class YouTubeMark extends StatelessWidget {
  const YouTubeMark({super.key, this.size = 24, this.color});
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: CustomPaint(painter: _YouTubeMarkPainter(color ?? IconTheme.of(context).color ?? brand.fg)),
  );
}

final class _YouTubeMarkPainter extends CustomPainter {
  const _YouTubeMarkPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final screen = Rect.fromCenter(center: size.center(Offset.zero), width: w, height: w * 0.7);
    final c = screen.center;
    final play = Path()
      ..moveTo(c.dx - w * 0.12, c.dy - w * 0.15)
      ..lineTo(c.dx + w * 0.16, c.dy)
      ..lineTo(c.dx - w * 0.12, c.dy + w * 0.15)
      ..close();
    final mark = Path()
      ..fillType = PathFillType.evenOdd
      ..addRRect(RRect.fromRectAndRadius(screen, Radius.circular(w * 0.2)))
      ..addPath(play, Offset.zero);
    canvas.drawPath(mark, Paint()..color = color..isAntiAlias = true);
  }

  @override
  bool shouldRepaint(_YouTubeMarkPainter old) => old.color != color;
}

// Buttons.

/// Around a show's page: the order it lists the episodes in, oldest first
/// or not. An episode started there plays on into the show's next, in
/// that order (Player.following).
final class ShowOrder extends InheritedWidget {
  const ShowOrder({super.key, required this.oldestFirst, required super.child});
  final bool oldestFirst;

  /// Null outside a show's page. Read when a play button is pressed.
  static bool? of(BuildContext context) => context.getInheritedWidgetOfExactType<ShowOrder>()?.oldestFirst;

  @override
  bool updateShouldNotify(ShowOrder old) => false;
}

/// The round play button beside an episode: ink on paper (DESIGN.md), a
/// pause while it plays, a spinner while it loads.
final class PlayButton extends StatelessWidget {
  const PlayButton({super.key, required this.episode, this.size = 40, this.onInk = false});
  final PodcastEpisode episode;
  final double size;
  final bool onInk;

  @override
  Widget build(BuildContext context) {
    final player = Services.of(context).player;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final current = player.holds(episode);
        final playing = current && player.playing;
        final loading = current && player.loading;
        final p = onInk ? brand.Palette.ink : brand.Surface.of(context);
        return Tooltip(
          message: playing ? 'Pause' : (episode.started ? 'Resume' : 'Play'),
          waitDuration: const Duration(milliseconds: 500),
          child: SizedBox.square(
            dimension: size,
            child: IconButton(
              padding: EdgeInsets.zero,
              style: p.play,
              onPressed: () {
                if (playing) return unawaited(player.pause());
                doneTyping();
                unawaited(startEpisode(context, episode, oldestFirst: ShowOrder.of(context)));
              },
              icon: loading
                ? SizedBox.square(
                    dimension: size * 0.4,
                    child: CircularProgressIndicator(strokeWidth: 2, color: p.onInk ? brand.ink : brand.white),
                  )
                : GlyphIcon(playing ? Glyphs.pause : Glyphs.play, size: size * 0.55),
            ),
          ),
        );
      },
    );
  }
}

/// A live stream's dot.
final class LiveDot extends StatelessWidget {
  const LiveDot({super.key, required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 7,
    child: DecoratedBox(decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
  );
}

/// Where the play button would be, on a video that can't play yet: it's live,
/// or still to come.
final class LiveTag extends StatelessWidget {
  const LiveTag({super.key, required this.live});
  final LiveState live;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final now = live == LiveState.live;
    return DecoratedBox(
      decoration: BoxDecoration(color: p.held, borderRadius: BorderRadius.circular(999)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (now) LiveDot(color: p.danger) else GlyphIcon(Glyphs.clock, size: 14, color: p.fgSoft),
          const SizedBox(width: 6),
          Text(
            now ? 'LIVE' : 'Upcoming',
            style: Theme.of(context).textTheme.labelLarge!.copyWith(color: now ? p.fg : p.fgSoft, fontSize: 12, height: 1.2),
          ),
        ]),
      ),
    );
  }
}

/// Takes focus out of a text field, which hides the software keyboard, as
/// pressing play does: the listener is done typing and wants to listen.
/// Focus anywhere else stays, so keyboard navigation keeps its place.
void doneTyping() {
  if (listenerTypes) FocusManager.instance.primaryFocus?.unfocus();
}

/// An episode's download, at a glance: offer, progress, done, or why not.
final class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.episode});
  final PodcastEpisode episode;

  @override
  Widget build(BuildContext context) {
    final downloads = Services.of(context).downloads;
    final p = brand.Surface.of(context);
    final (tip, icon, action) = switch (episode.downloadState) {
      DownloadState.none => (
        'Download',
        GlyphIcon(Glyphs.downloadCircle, size: 22, color: p.fgSoft),
        () => downloadEpisode(context, episode),
      ),
      DownloadState.queued => (
        '${episode.downloadError ?? 'Waiting to download'} · Cancel',
        SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.fgFaint)),
        () => downloads.cancel(episode),
      ),
      DownloadState.downloading => (
        'Downloading ${(episode.downloadProgress * 100).round()}% · Cancel',
        SizedBox.square(
          dimension: 18,
          child: CircularProgressIndicator(
            strokeWidth: 2.2,
            value: episode.downloadProgress > 0 ? episode.downloadProgress : null,
            color: p.link,
            backgroundColor: p.track,
          ),
        ),
        () => downloads.cancel(episode),
      ),
      DownloadState.done => (
        'Downloaded · Delete download',
        GlyphIcon(Glyphs.checkCircle, size: 22, color: p.ok),
        () => downloads.delete(episode),
      ),
      DownloadState.failed when wantsYouTube(episode.downloadError) => (
        '${youTubeSignInNote(episode.downloadError)} · Sign in to YouTube',
        GlyphIcon(Glyphs.alert, size: 22, color: p.danger),
        () => _toYouTube(context, () => unawaited(downloadEpisode(context, episode))),
      ),
      DownloadState.failed => (
        '${episode.downloadError ?? 'The download failed'} · Try again',
        GlyphIcon(Glyphs.alert, size: 22, color: p.danger),
        () => downloadEpisode(context, episode),
      ),
    };
    return Tooltip(
      message: tip,
      waitDuration: const Duration(milliseconds: 400),
      child: IconButton(
        onPressed: () => unawaited(action()),
        style: IconButton.styleFrom(hoverColor: p.held),
        icon: icon,
      ),
    );
  }
}

/// What else can be done with an episode, grouped by job.
List<Widget> episodeActions(
  BuildContext context,
  PodcastEpisode e, {
  bool showLink = false,
  bool inPlayer = false,
  bool includeShare = true,
  List<Widget> playbackLeading = const [],
  List<Widget> curate = const [],
  List<Widget> danger = const [],
}) {
  final s = Services.of(context);
  final queued = s.library.queued(e.id);
  final current = s.player.holds(e);
  final show = s.library.podcast(e.podcastId);
  final playable = e.live == null;
  final offline = playable || e.downloaded ? _downloadActions(context, e) : (actions: const <Widget>[], delete: const <Widget>[]);
  final showDest = showLink && !(inPlayer && (show?.isYouTube ?? false));
  final showName = (show?.title ?? e.podcastTitle).trim();
  final channelName = _channelLabel(e, show);
  final externalUrl = switch (e.videoId) {
    final video? => youTubeVideoUrl(video),
    null => switch (e.link) {
      final link? when Uri.tryParse(link)?.hasScheme ?? false => link,
      _ => null,
    },
  };
  return menuGroups([
    [
      ...playbackLeading,
      if (playable && !current) ...[
        MenuEntry('Play next', icon: Glyphs.queue, onPressed: () => unawaited(queueEpisodes(context, [e], first: true))),
        if (queued)
          MenuEntry('Remove from Up Next', icon: Glyphs.queueRemove, onPressed: () => s.library.dequeue(e.id))
        else
          MenuEntry('Play last', icon: Glyphs.queueAdd, onPressed: () => unawaited(queueEpisodes(context, [e]))),
      ],
      if (!playable)
        ...[]
      else if (e.played)
        MenuEntry('Mark as unplayed', icon: Glyphs.rewind, onPressed: () => s.library.setPlayed([e.id], false))
      else
        MenuEntry('Mark as played', icon: Glyphs.checkDouble, onPressed: () {
          if (current) {
            unawaited(s.player.markPlayedAndNext());
          } else {
            s.library.setPlayed([e.id], true);
          }
        }),
    ],
    offline.actions,
    curate,
    [
      if (includeShare && (sharedEpisodeAddress(context, e, show) != null || episodeUrl(e) != null))
        MenuEntry('Share…', icon: Glyphs.share, onPressed: () => unawaited(showShareSheet(context, e, at: episodePosition(s, e)))),
    ],
    [
      if (showDest)
        MenuEntry(
          show?.isYouTube ?? false
            ? 'Go to video'
            : showName.isNotEmpty
            ? 'Go to “$showName”'
            : (show?.isChannel ?? false ? 'Go to channel' : 'Go to show'),
          icon: show?.isYouTube ?? false
            ? Glyphs.video
            : (show?.isChannel ?? false ? Glyphs.channel : Glyphs.podcast),
          onPressed: () => openShowPage(context, e.podcastId),
        ),
      if (hasChannel(e, show))
        MenuEntry(
          channelName != null && (!showDest || channelName != showName) ? 'Go to “$channelName”' : 'Go to channel',
          icon: Glyphs.channel,
          onPressed: () => unawaited(openChannelOf(context, e)),
        ),
      if (externalUrl != null)
        MenuEntry(
          e.videoId == null ? 'Open episode page' : 'Open on YouTube',
          icon: Glyphs.external,
          onPressed: () => unawaited(launchUrl(Uri.parse(externalUrl), mode: LaunchMode.externalApplication)),
        ),
    ],
    [
      ...offline.delete,
      ...danger,
    ],
  ]);
}

String? _channelLabel(PodcastEpisode e, Podcast? show) {
  final raw = (e.channel ?? (show?.isYouTube ?? false ? e.podcastAuthor : null))?.trim();
  if (raw == null || raw.isEmpty || raw == 'YouTube') return null;
  return raw;
}

/// Whether [e], of [show], is a YouTube video whose channel's page isn't its
/// show's own.
bool hasChannel(PodcastEpisode e, Podcast? show) => e.videoId != null && !(show?.isChannel ?? false) && show?.tabOf == null;

({List<Widget> actions, List<Widget> delete}) _downloadActions(BuildContext context, PodcastEpisode e) {
  final downloads = Services.of(context).downloads;
  MenuEntry download(String label, {bool? video}) => MenuEntry(
    label,
    icon: video ?? false ? Glyphs.video : Glyphs.download,
    onPressed: () => unawaited(downloadEpisode(context, e, video: video)),
  );
  final video = e.videoDownloads && e.videoPath == null;
  return switch (e.downloadState) {
    DownloadState.queued || DownloadState.downloading => (
      actions: [MenuEntry('Cancel download', icon: Glyphs.close, onPressed: () => unawaited(downloads.cancel(e)))],
      delete: const [],
    ),
    DownloadState.none || DownloadState.failed || DownloadState.done => (
      actions: [
        if (!e.downloaded)
          if (!video)
            download('Download')
          else if (downloads.withVideo(e)) ...[
            download('Download video', video: true),
            download('Download audio', video: false),
          ] else ...[
            download('Download audio', video: false),
            download('Download video', video: true),
          ]
        else if (video)
          download('Download video', video: true),
      ],
      delete: [
        if (e.downloaded || e.videoPath != null)
          MenuEntry('Delete download', icon: Glyphs.trash, danger: true, onPressed: () => unawaited(downloads.delete(e))),
      ],
    ),
  };
}

/// Formats [d] as `M:SS` or `H:MM:SS` for timestamp share labels.
String formatClock(Duration d) {
  final total = d.inSeconds.clamp(0, 1 << 30);
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = (total % 60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}

Duration? episodePosition(Services s, PodcastEpisode e) {
  final pos = s.player.holds(e) ? s.player.position : e.position;
  return pos > Duration.zero ? pos : null;
}


/// Dismissible banner shown only in the browser app (`app.listenjar.com`)
/// to nudge shared-link visitors toward the native app for background play and
/// offline downloads.
final class WebAppInstallNudge extends StatefulWidget {
  const WebAppInstallNudge({super.key});
  static bool _dismissed = false;

  @override
  State<WebAppInstallNudge> createState() => _WebAppInstallNudgeState();
}

final class _WebAppInstallNudgeState extends State<WebAppInstallNudge> {
  @override
  Widget build(BuildContext context) {
    if (!kIsWeb || WebAppInstallNudge._dismissed) return const SizedBox.shrink();
    final text = Theme.of(context).textTheme;
    final dismiss = IconButton(
      tooltip: 'Dismiss',
      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
      onPressed: () => setState(() => WebAppInstallNudge._dismissed = true),
      icon: const GlyphIcon(Glyphs.close, size: 16, color: brand.snowSoft),
    );
    final message = Text(
      'Get the Listenjar app for screen-off playback and offline downloads.',
      style: text.bodySmall!.copyWith(color: brand.snow),
    );
    return LayoutBuilder(builder: (context, box) {
      final narrow = box.maxWidth < 520;
      return Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: EdgeInsets.fromLTRB(16, narrow ? 12 : 10, 6, narrow ? 12 : 10),
        decoration: BoxDecoration(
          color: brand.inkFloat,
          borderRadius: BorderRadius.circular(brand.radiusTile),
          border: Border.all(color: brand.inkLine),
        ),
        child: narrow
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
                logoTile(size: 26),
                const SizedBox(width: 10),
                Expanded(child: message),
                dismiss,
              ]),
              const SizedBox(height: 10),
              getTheApp(context),
            ])
          : Row(children: [
              logoTile(size: 28),
              const SizedBox(width: 12),
              Expanded(child: message),
              const SizedBox(width: 12),
              getTheApp(context),
              const SizedBox(width: 2),
              dismiss,
            ]),
      );
    });
  }
}

/// The page that stands for [e] when it's shared: a YouTube video's watch
/// page, or the episode's own page; null when it has neither.
String? episodeUrl(PodcastEpisode e) => switch (e) {
  PodcastEpisode(youtubeId: final id?) => 'https://www.youtube.com/watch?v=$id',
  PodcastEpisode(link: final link?) when Uri.tryParse(link)?.hasScheme ?? false => link,
  _ => null,
};

/// Hands [url] to the platform share sheet (native share sheet on iOS,
/// Android, macOS, Windows, and Web Share–capable browsers; copies the link
/// with confirmation on Linux and desktop browsers without Web Share).
Future<void> shareLink(BuildContext context, String url, {String? title}) async {
  final note = await sharePlatformLink(context, url, title: title);
  if (note != null && context.mounted) tell(context, note);
}

final class EpisodeMenu extends StatelessWidget {
  const EpisodeMenu({
    super.key,
    required this.episode,
    this.showLink = false,
    this.inPlayer = false,
    this.includeShare = true,
    this.tone,
    this.playbackLeading = const [],
    this.curate = const [],
    this.danger = const [],
    this.buttonSize,
  });
  final PodcastEpisode episode;
  final bool showLink;
  final bool inPlayer;
  final bool includeShare;

  /// The surface's own when not given.
  final MenuTone? tone;

  /// Rows at the start of the playback/queue group.
  final List<Widget> playbackLeading;

  /// Rows in the library / podcast curation group.
  final List<Widget> curate;

  /// Additional destructive rows in the bottom danger group.
  final List<Widget> danger;

  /// Fixed square size for the More button when matching sibling bar controls.
  final double? buttonSize;

  @override
  Widget build(BuildContext context) {
    final tone = this.tone ?? brand.Surface.of(context).menu;
    final items = episodeActions(
      context,
      episode,
      showLink: showLink,
      inPlayer: inPlayer,
      includeShare: includeShare,
      playbackLeading: playbackLeading,
      curate: curate,
      danger: danger,
    );
    return Dropdown(
      tone: tone,
      align: MenuAlign.end,
      items: items,
      builder: (context, menu) => MoreButton(menu: menu, tone: tone, size: buttonSize),
    );
  }
}

// The episode row.

/// An episode in a list: when and how long, its title, how far the
/// listener got, and play, download and more. Clicking it opens its notes.
final class EpisodeRow extends StatefulWidget {
  const EpisodeRow({super.key, required this.episode, this.withShow = false, this.thumbnail = false, this.trailing});
  final PodcastEpisode episode;

  /// Lists across shows put the show's cover and name on each row.
  final bool withShow;

  /// A show's own page puts each episode's picture on its row: a video's
  /// 16:9 thumbnail, as YouTube lists them, else the episode's square art,
  /// or the show's when it has none.
  final bool thumbnail;
  final Widget? trailing;

  @override
  State<EpisodeRow> createState() => _EpisodeRowState();
}

final class _EpisodeRowState extends State<EpisodeRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final e = widget.episode;
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    final narrow = MediaQuery.sizeOf(context).width < 520;
    double? progressAt(Duration place) => switch (e.duration) {
      final d? when place > Duration.zero && !e.played && d > Duration.zero => (place.inMilliseconds / d.inMilliseconds).clamp(0.0, 1.0),
      _ => null,
    };
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: brand.quick,
        curve: brand.easeOutExpo,
        decoration: BoxDecoration(
          color: _hover ? p.hover : p.hover.withValues(alpha: 0),
          borderRadius: BorderRadius.circular(14),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => showEpisode(context, e),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 4, 12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
              if (widget.withShow) ...[
                Artwork(url: e.artwork, title: e.podcastTitle, size: narrow ? 48 : 56),
                const SizedBox(width: 14),
              ] else if (widget.thumbnail && e.widescreen) ...[
                Artwork(url: e.artwork, title: e.title, size: narrow ? 80 : 96, height: (narrow ? 80 : 96) * 9 / 16, radius: 8),
                const SizedBox(width: 14),
              ] else if (widget.thumbnail) ...[
                Artwork(url: e.artwork, title: e.title, size: narrow ? 48 : 56, radius: 8),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: PlaceBuilder(episode: e, builder: (context, place) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                    episodeMeta(e, withShow: widget.withShow, place: place),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall!.copyWith(
                      color: p.fgSoft,
                      fontSize: 13,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    e.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: text.titleMedium!.copyWith(
                      color: e.played ? p.fgSoft : p.fg,
                      fontSize: 15.5,
                      height: 1.3,
                    ),
                  ),
                  if (progressAt(place) case final progress?) ...[
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(2),
                      child: SizedBox(
                        width: 120,
                        height: 3,
                        child: LinearProgressIndicator(value: progress, color: p.link, backgroundColor: p.track),
                      ),
                    ),
                  ],
                ])),
              ),
              const SizedBox(width: 8),
              if (!narrow && e.live == null) DownloadButton(episode: e),
              ?widget.trailing,
              EpisodeMenu(episode: e, showLink: widget.withShow),
              const SizedBox(width: 4),
              if (e.live case final live?) LiveTag(live: live) else PlayButton(episode: e),
              const SizedBox(width: 8),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A panel of rows, the dashboard's list surface: white on paper with the
/// soft shadow, a faint tile on ink with none (DESIGN.md "The
/// Glow-Not-Border Rule").
Widget rowsPanel(List<Widget> rows) => Builder(builder: (context) {
  final p = brand.Surface.of(context);
  return DecoratedBox(
    decoration: BoxDecoration(
      color: p.panel,
      borderRadius: BorderRadius.circular(brand.radiusTile + 4),
      boxShadow: p.onInk ? null : const [brand.shadowSoft],
    ),
    child: Padding(
      padding: const EdgeInsets.all(6),
      child: Column(children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) Divider(height: 1, thickness: 1, indent: 12, endIndent: 12, color: p.line),
          row,
        ],
      ]),
    ),
  );
});

/// [rowsPanel] as a sliver, its rows built as they scroll into view.
/// [indexOf] says where a row went by its key.
Widget sliverRowsPanel({required int count, required Widget Function(BuildContext context, int index) row, int? Function(Key key)? indexOf}) =>
  Builder(builder: (context) {
    final p = brand.Surface.of(context);
    return DecoratedSliver(
      decoration: BoxDecoration(
        color: p.panel,
        borderRadius: BorderRadius.circular(brand.radiusTile + 4),
        boxShadow: p.onInk ? null : const [brand.shadowSoft],
      ),
      sliver: SliverPadding(
        padding: const EdgeInsets.all(6),
        sliver: SliverList.separated(
          itemCount: count,
          itemBuilder: row,
          separatorBuilder: (_, _) => Divider(height: 1, thickness: 1, indent: 12, endIndent: 12, color: p.line),
          findItemIndexCallback: indexOf,
        ),
      ),
    );
  });

/// Rows on their way, as [EpisodeRow] lays them out: the videos of a
/// playlist or channel YouTube is listing.
List<Widget> episodeSkeletons(int count) => [for (var i = 0; i < count; i++) _EpisodeSkeleton(i)];

final class _EpisodeSkeleton extends StatelessWidget {
  const _EpisodeSkeleton(this.index);
  final int index;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final width = MediaQuery.sizeOf(context).width < 520 ? 80.0 : 96.0;
    Widget bar(double factor, double height) => FractionallySizedBox(
      widthFactor: factor,
      child: Container(height: height, decoration: BoxDecoration(color: p.track, borderRadius: BorderRadius.circular(4))),
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: Row(children: [
        Container(width: width, height: width * 9 / 16, decoration: BoxDecoration(color: p.track, borderRadius: BorderRadius.circular(8))),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            bar(0.12, 11),
            const SizedBox(height: 8),
            bar(0.62 - index % 4 * 0.08, 14),
          ]),
        ),
      ]),
    );
  }
}

/// A section's heading, in the display voice, with an optional action.
Widget sectionHeading(BuildContext context, String title, {Widget? action, double top = 32}) => Padding(
  padding: EdgeInsets.only(top: top, bottom: 12),
  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
    Expanded(child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
    ?action,
  ]),
);

/// A page's title, in the dashboard's h1 voice.
Widget pageTitle(BuildContext context, String title, {List<Widget> actions = const []}) => Padding(
  padding: const EdgeInsets.only(bottom: 8),
  child: Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
    Expanded(
      child: Text(
        title,
        style: Theme.of(context).textTheme.headlineMedium!.copyWith(fontSize: MediaQuery.sizeOf(context).width < 520 ? 30 : 36),
      ),
    ),
    ...actions,
  ]),
);

/// What a screen says while it has nothing, and the way forward.
final class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.title, required this.body, this.actions = const []});
  final String title;
  final String body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return brand.panel(
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: text.titleLarge),
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Text(body, style: text.bodyMedium!.copyWith(color: brand.Surface.of(context).fgSoft)),
        ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 22),
          CardActions(actions),
        ],
      ]),
    );
  }
}

/// A card's buttons, the main one first: side by side where there's room, and
/// on a phone one under another, each as wide as the card and as tall as a
/// sheet's, with its label in the middle.
final class CardActions extends StatelessWidget {
  const CardActions(this.buttons, {super.key});
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (context, box) {
    // Two of the longest labels, as large as the listener reads them.
    if (box.maxWidth >= MediaQuery.textScalerOf(context).scale(400)) return Wrap(spacing: 10, runSpacing: 10, children: buttons);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      // Room for the main one's shadow.
      spacing: 12,
      children: [for (final button in buttons) ConstrainedBox(constraints: const BoxConstraints(minHeight: 50), child: button)],
    );
  });
}

/// A quiet notice of something that went wrong, with what it said; in the
/// colors of the surface it lands on, paper or ink. One the installed app
/// wouldn't have ([wantsApp]), or Cloudflare not taking the browser for a
/// person ([notAPerson]), says so instead, with the way past it; YouTube
/// wanting its own sign-in ([wantsYouTube]) is no error, and gets its card.
/// When [retry] is given, Try again sits inside the banner alongside any recovery button so
/// narrow layouts stack cleanly instead of squeezing the card.
Widget problem(BuildContext context, String message, {Object? error, bool youtube = false, VoidCallback? retry}) => Tooltip(
  message: error == null ? '' : '$error',
  child: Builder(builder: (context) {
    final p = brand.Surface.of(context);
    if (wantsYouTube(error)) {
      return Align(
        alignment: Alignment.centerLeft,
        heightFactor: 1,
        child: YouTubeSignInCard(error: error, onInk: p.onInk, then: retry),
      );
    }
    final (said, way) = switch (error) {
      final e when notAPerson(e) => (notConfirmed, signInInstead(context, onInk: p.onInk)),
      final e when wantsApp(e, youtube: youtube) => (browserYouTubeNote(e), getTheApp(context)),
      _ => (message, null),
    };
    final actions = <Widget>[
      ?way,
      if (retry != null)
        TextButton(
          style: p.button(brand.Tone.quiet, brand.ButtonSize.md),
          onPressed: retry,
          child: const Text('Try again'),
        ),
    ];
    return LayoutBuilder(builder: (context, box) {
      final stack = actions.isNotEmpty && box.maxWidth < (actions.length > 1 ? 560 : 460);
      return Container(
        padding: EdgeInsets.fromLTRB(14, 10, actions.isNotEmpty && !stack ? 10 : 14, 10),
        decoration: BoxDecoration(
          color: p.danger.withValues(alpha: p.onInk ? 0.14 : 0.08),
          borderRadius: BorderRadius.circular(14),
          border: p.onInk ? Border.all(color: p.danger.withValues(alpha: 0.22)) : null,
        ),
        child: stack
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 1), child: GlyphIcon(Glyphs.alert, size: 18, color: p.danger)),
                const SizedBox(width: 10),
                Expanded(child: Text(said, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fg))),
              ]),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
            ])
          : Row(children: [
              GlyphIcon(Glyphs.alert, size: 18, color: p.danger),
              const SizedBox(width: 10),
              Expanded(child: Text(said, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fg))),
              if (actions.isNotEmpty) ...[
                const SizedBox(width: 12),
                for (var i = 0; i < actions.length; i++) ...[if (i > 0) const SizedBox(width: 8), actions[i]],
              ],
            ]),
      );
    });
  }),
);

/// Settings' account page, which signs in: a session needs no word from
/// Cloudflare that a person is here, so it's the way past [notAPerson].
Widget signInInstead(BuildContext context, {bool onInk = false}) => TextButton(
  style: onInk ? brand.Palette.ink.button(brand.Tone.quiet) : brand.Surface.of(context).button(brand.Tone.accent),
  onPressed: _toSignIn(context),
  child: const Text('Sign in'),
);

/// Closes what's over the window (Now Playing, a sheet) for the account's
/// page in Settings.
VoidCallback _toSignIn(BuildContext context) {
  final navigation = Navigation.of(context);
  final root = Navigator.of(context, rootNavigator: true);
  return () {
    root.popUntil((route) => route.isFirst);
    navigation.openSettings(SettingsPane.account);
  };
}

/// Opens YouTube's sign-in page: the way past an error that [wantsYouTube],
/// and [then] what it stopped. YouTube's mark on a tint, for where there's
/// room for a button alone; [YouTubeSignInCard] says why too. Never the solid
/// accent: that's Play's.
Widget youTubeSignInButton(BuildContext context, {String label = 'Sign in to YouTube', bool onInk = false, VoidCallback? then}) {
  final p = onInk ? brand.Palette.ink : brand.Surface.of(context);
  return TextButton(
    style: p.button(brand.Tone.tint, brand.ButtonSize.md)
      .copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.fromLTRB(14, 0, 16, 0))),
    onPressed: () => unawaited(_toYouTube(context, then)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      YouTubeMark(size: 20, color: p.link),
      const SizedBox(width: 8),
      Text(label),
    ]),
  );
}

/// YouTube asking the listener to sign in, in place of an [error] that
/// [wantsYouTube]: its mark, why, and the way to Google's page, [then] what it
/// stopped. One button, all of it, as Settings' own way to sign in is.
final class YouTubeSignInCard extends StatelessWidget {
  const YouTubeSignInCard({super.key, required this.error, this.onInk = false, this.then});
  final Object? error;

  /// In the player, whose ink no [brand.Surface] says.
  final bool onInk;
  final VoidCallback? then;

  @override
  Widget build(BuildContext context) {
    final p = onInk ? brand.Palette.ink : brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: TextButton(
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.fromLTRB(12, 12, 12, 12)),
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          animationDuration: brand.quick,
          elevation: const WidgetStatePropertyAll(0),
          overlayColor: const WidgetStatePropertyAll(Color(0x00000000)),
          backgroundColor: WidgetStateProperty.fromMap({
            WidgetState.hovered: p.onInk ? p.hover : p.tintHover,
            WidgetState.any: p.onInk ? p.panel : p.tint,
          }),
          shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(brand.radiusTile),
            side: states.contains(WidgetState.focused) ? brand.focusSide : BorderSide(color: p.onInk ? p.line : p.tint),
          )),
        ),
        onPressed: () => unawaited(_toYouTube(context, then)),
        child: Row(children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(color: p.onInk ? p.tint : brand.white, shape: BoxShape.circle),
            child: Center(child: YouTubeMark(size: 24, color: p.link)),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
              Text('Sign in to YouTube', style: text.titleMedium!.copyWith(fontSize: 15, color: p.fg)),
              const SizedBox(height: 2),
              Text(youTubeSignInWhy(error), style: text.bodySmall!.copyWith(fontSize: 13.5, color: p.fgSoft)),
            ]),
          ),
          const SizedBox(width: 8),
          GlyphIcon(Glyphs.chevronRight, color: p.fgSoft),
        ]),
      ),
    );
  }
}

Future<void> _toYouTube(BuildContext context, [VoidCallback? then]) async {
  // They did since, elsewhere in the app: only another try is left.
  if (Services.of(context).youtube.account.state.value is YouTubeSignedIn) return then?.call();
  // The page outlives what asked for it: a sheet, a row, a snack bar.
  if (await signInToYouTube(Navigator.of(context, rootNavigator: true).context)) then?.call();
}

/// The installed apps' download page.
void openDownload() => unawaited(launchUrl(currentConfig().web.resolve('/download'), mode: LaunchMode.externalApplication));

/// Where the installed app is: what the web app offers beside an error that
/// [wantsApp], and in [WebAppInstallNudge]. Solid periwinkle with the
/// download glyph and accent shadow, 44pt tall so it reads clearly on both
/// ink and paper.
Widget getTheApp(BuildContext context, {String label = 'Get the app'}) => brand.accentShadow(
  enabled: true,
  child: TextButton(
    style: brand.Surface.of(context).button(brand.Tone.accent),
    onPressed: openDownload,
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      const GlyphIcon(Glyphs.download, size: 17, color: brand.white),
      const SizedBox(width: 8),
      Text(label),
    ]),
  ),
);

/// Soft raised card on ink explaining a browser YouTube failure and offering
/// the installed app as the primary 44pt periwinkle action.
Widget browserAppCard(BuildContext context, Object? error) {
  final text = Theme.of(context).textTheme;
  final (:headline, :detail) = browserYouTubeCopy(error);
  return Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Container(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
        decoration: BoxDecoration(
          color: brand.inkFloat,
          borderRadius: BorderRadius.circular(brand.radiusTile),
          border: Border.all(color: brand.inkLine),
        ),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text.rich(
            textAlign: TextAlign.center,
            TextSpan(
              style: text.bodySmall!.copyWith(color: brand.snow, fontWeight: FontWeight.w600),
              children: [
                const WidgetSpan(
                  alignment: PlaceholderAlignment.middle,
                  child: Padding(
                    padding: EdgeInsets.only(right: 6),
                    child: GlyphIcon(Glyphs.alert, size: 16, color: brand.dangerOnInk),
                  ),
                ),
                TextSpan(text: headline),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            detail,
            textAlign: TextAlign.center,
            style: text.bodySmall!.copyWith(color: brand.snowSoft),
          ),
          const SizedBox(height: 14),
          getTheApp(context, label: 'Get the Listenjar app'),
        ]),
      ),
    ),
  );
}

/// The network is gone: said once, calmly, with what still works.
final class OfflineLine extends StatelessWidget {
  const OfflineLine({super.key, this.message = 'Offline · showing what’s saved here'});
  final String message;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      GlyphIcon(Glyphs.cloudOff, size: 15, color: p.fgFaint),
      const SizedBox(width: 8),
      Flexible(child: Text(message, style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft))),
    ]);
  }
}

/// How long ago [when] was.
String ago(DateTime when) {
  final past = DateTime.now().difference(when);
  String many(int n, String unit) => '$n ${n == 1 ? unit : '${unit}s'} ago';
  if (past.inMinutes < 1) return 'just now';
  if (past.inHours < 1) return '${past.inMinutes} min ago';
  return past.inDays < 1 ? many(past.inHours, 'hour') : many(past.inDays, 'day');
}

/// When a show's episodes last changed, and when YouTube last answered for
/// new ones, whether or not there were any.
List<String> syncStamps({DateTime? changed, DateTime? checked}) => [
  if (changed != null) 'updated ${ago(changed)}',
  if (checked != null) 'checked ${ago(checked)}',
];

/// Builds again every minute: a line that says how long ago something was
/// moves on by itself.
final class EveryMinute extends StatefulWidget {
  const EveryMinute({super.key, required this.builder});
  final WidgetBuilder builder;

  @override
  State<EveryMinute> createState() => _EveryMinuteState();
}

final class _EveryMinuteState extends State<EveryMinute> {
  late final _timer = Timer.periodic(const Duration(minutes: 1), (_) => setState(() {}));

  @override
  void initState() {
    super.initState();
    _timer;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}

/// Says what happened, at the bottom of the window, with the [next] step to
/// take if there's one; what went wrong, when
/// given an [error] the installed app wouldn't have ([wantsApp]) or one of
/// Cloudflare's ([notAPerson]), as [problem] does. It takes the place of the
/// note there now, or with [after] comes once that one has had its time.
void tell(BuildContext context, String message, {Object? error, bool youtube = false, SnackBarAction? next, bool after = false}) {
  final (said, action) = switch (error) {
    final e when notAPerson(e) => (notConfirmed, SnackBarAction(label: 'Sign in', onPressed: _toSignIn(context))),
    final e when wantsApp(e, youtube: youtube) => (
      browserYouTubeNote(e),
      SnackBarAction(label: 'Get the app', textColor: brand.accentLight, onPressed: openDownload),
    ),
    final e when wantsYouTube(e) => (
      youTubeSignInNote(e),
      SnackBarAction(label: 'Sign in', textColor: brand.accentLight, onPressed: () => unawaited(_toYouTube(context))),
    ),
    _ => (message, next),
  };
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (!after) messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(
    content: Text(said),
    action: action,
    duration: action != null ? const Duration(seconds: 8) : const Duration(seconds: 4),
  ));
}

// The episode sheet.

/// Opens [episode]'s page over the window: its show, when, how long, the
/// actions, and the show notes, whose timestamps seek. While it's open, its
/// address (addresses.dart) is the window's.
Future<void> showEpisode(BuildContext context, PodcastEpisode episode) async {
  final open = Navigation.of(context).episode;
  final before = open.value;
  open.value = episode.id;
  try {
    await _showEpisode(context, episode);
  } finally {
    if (open.value == episode.id) open.value = before;
  }
}

Future<void> _showEpisode(BuildContext context, PodcastEpisode episode) {
  final wide = MediaQuery.sizeOf(context).width >= 760;
  final sheet = EpisodeSheet(episodeId: episode.id);
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: brand.Surface.of(context).panelSheet,
        insetPadding: const EdgeInsets.all(40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680, maxHeight: 760), child: sheet),
      ),
    );
  }
  return showSheet(context, (context) => FractionallySizedBox(heightFactor: 0.9, child: sheet), panels: true);
}

/// A sheet from the bottom of the window, to its very end: what's in it pads
/// itself by the bottom inset. One that holds [panels] has a page's ground.
Future<void> showSheet(BuildContext context, WidgetBuilder builder, {double maxWidth = double.infinity, bool panels = false}) {
  final navigator = Navigator.of(context, rootNavigator: true);
  final words = MaterialLocalizations.of(context);
  return navigator.push(_SheetRoute(
    panels: panels,
    capturedThemes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierLabel: words.scrimLabel,
    barrierOnTapHint: words.scrimOnTapHint(words.bottomSheetLabel),
    constraints: BoxConstraints(maxWidth: maxWidth),
    builder: (context) => brand.bars(brand.Surface.of(context), child: builder(context)),
  ));
}

/// [showModalBottomSheet]'s route, whose ground follows the mode while it's
/// open: that one keeps the colour it opened in.
final class _SheetRoute extends ModalBottomSheetRoute<void> {
  _SheetRoute({
    required super.builder,
    required super.capturedThemes,
    required super.barrierLabel,
    required super.barrierOnTapHint,
    required super.constraints,
    required this.panels,
  }) : super(
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    // On a phone half closed, the half in the hand, or the one with the page
    // (duo.dart).
    anchorPoint: const Offset(double.maxFinite, double.maxFinite),
    shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(brand.radiusSheet))),
  );
  final bool panels;

  @override
  Color get backgroundColor {
    // The window's, not the page's it opened from: a sleeve is always ink.
    final p = brand.Surface.of(navigator!.context);
    return panels ? p.panelSheet : p.sheet;
  }
}

/// Opens a video that doesn't play here where it does.
final class OpenOnYouTube extends StatelessWidget {
  const OpenOnYouTube({super.key, required this.url, required this.tone, this.pill = false});
  final String url;
  final brand.Tone tone;

  /// On a sleeve, where it takes the Play pill's place and shape.
  final bool pill;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return TextButton.icon(
      style: pill
        ? p.button(tone).copyWith(
            minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
            visualDensity: VisualDensity.standard,
            shape: WidgetStateProperty.resolveWith((states) => StadiumBorder(
              side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff,
            )),
          )
        : p.button(tone, brand.ButtonSize.sm),
      onPressed: () => unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)),
      icon: const GlyphIcon(Glyphs.external, size: 18),
      label: const Text('Open on YouTube'),
    );
  }
}

final class EpisodeSheet extends StatefulWidget {
  const EpisodeSheet({super.key, required this.episodeId});
  final int episodeId;

  @override
  State<EpisodeSheet> createState() => _EpisodeSheetState();
}

final class _EpisodeSheetState extends State<EpisodeSheet> {
  final _life = CancellationToken();

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
    WidgetsBinding.instance.addPostFrameCallback((_) => _takeFocus());
  }

  /// A link opens the show's page in the same frame, under this
  /// (shared_links.dart), and that page is built last and has the focus: the
  /// keys, escape too, would go to it.
  void _takeFocus() {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final scope = FocusScope.of(context);
    if (!scope.hasFocus) scope.requestFocus();
  }

  /// Asks YouTube for a video's own page when its date or notes aren't
  /// known yet, so opening it fills both across every show that has it.
  Future<void> _ask() async {
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    final s = Services.of(context);
    final e = s.library.episode(widget.episodeId);
    final id = e?.youtubeId;
    if (id == null || e!.live != null) return;
    if (e.publishedAt != null && e.publishedWithin == null && s.library.description(e.id).isNotEmpty) return;
    try {
      await s.podcasts.videoPage(id, _life.merge(TimeoutCancellationToken(const Duration(seconds: 30))));
    } catch (err) {
      if (!_life.isCancelled) _log.fine('Couldn’t ask for video $id', err);
    }
  }

  @override
  void dispose() {
    _life.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: s.library,
      builder: (context, _) {
        final e = s.library.episode(widget.episodeId);
        final p = brand.Surface.of(context);
        if (e == null) return const SizedBox(height: 200);
        final show = s.library.podcast(e.podcastId);
        final single = show?.isYouTube ?? false;
        return CustomScrollView(slivers: [
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(28, 24, 28, 8),
            sliver: SliverList.list(children: [
              Row(children: [
                Artwork(url: e.artwork, title: e.podcastTitle, size: 64),
                const SizedBox(width: 16),
                Expanded(
                  child: InkWell(
                    borderRadius: BorderRadius.circular(8),
                    onTap: () {
                      if (single) return unawaited(openChannelOf(context, e));
                      final navigation = Navigation.of(context);
                      Navigator.of(context).pop();
                      navigation.openShow(e.podcastId);
                    },
                    child: Text(
                      e.from,
                      style: text.titleMedium!.copyWith(color: p.link),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ]),
              const SizedBox(height: 20),
              Text(e.title, style: text.titleLarge!.copyWith(fontSize: 24, height: 1.2)),
              const SizedBox(height: 8),
              Text(
                episodeMeta(e),
                style: text.bodySmall!.copyWith(color: p.fgSoft, fontFeatures: const [FontFeature.tabularFigures()]),
              ),
              // A playlist's videos are their channels'.
              if (!single && hasChannel(e, show) && e.channel != null && e.channel != e.from)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => unawaited(openChannelOf(context, e)),
                    style: TextButton.styleFrom(
                      foregroundColor: p.link,
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 44),
                      textStyle: text.titleMedium!.copyWith(fontSize: 14),
                    ),
                    child: Text(e.channel!),
                  ),
                )
              else
                const SizedBox(height: 18),
              Row(children: [
                if (e.live case final live?) ...[
                  LiveTag(live: live),
                  const SizedBox(width: 12),
                  OpenOnYouTube(url: youTubeVideoUrl(e.videoId!), tone: brand.Tone.ink),
                ] else ...[
                  PlayButton(episode: e, size: 48),
                  const SizedBox(width: 8),
                  DownloadButton(episode: e),
                ],
                EpisodeMenu(episode: e),
              ]),
              const SizedBox(height: 18),
              Divider(height: 1, color: p.line),
              const SizedBox(height: 18),
            ]),
          ),
          SliverPadding(
            padding: EdgeInsets.fromLTRB(28, 0, 28, 32 + MediaQuery.paddingOf(context).bottom),
            sliver: SliverToBoxAdapter(child: ShowNotes(html: s.library.description(e.id), episode: e)),
          ),
        ]);
      },
    );
  }
}

// Show notes.

final _timestamp = RegExp(r'\b(?:(\d{1,2}):)?(\d{1,2}):(\d{2})\b');

/// `https://…`, `http://…` or `www.…`, up to the next space.
final _webAddress = RegExp(r'\b(?:https?://|www\.)[^\s<>"]+', caseSensitive: false);

/// An episode's notes as the feed wrote them: paragraphs, lists, bold and
/// links kept; scripts, styles and images dropped. Web addresses written
/// as plain text are links too; a long press or right-click on a link
/// offers Copy link. A timestamp plays the episode from there.
final class ShowNotes extends StatefulWidget {
  const ShowNotes({super.key, required this.html, this.episode, this.onInk = false});
  final String html;
  final PodcastEpisode? episode;

  /// In the player, whose ink no [brand.Surface] says.
  final bool onInk;

  @override
  State<ShowNotes> createState() => _ShowNotesState();
}

final class _ShowNotesState extends State<ShowNotes> {
  brand.Palette get _p => widget.onInk ? brand.Palette.ink : brand.Surface.of(context);

  final _recognizers = <TapGestureRecognizer>[];

  /// Each link's address, by its span.
  var _links = Expando<Uri>();
  final _text = GlobalKey();

  /// The link last pressed, for the selection menu's Copy link.
  Uri? _pressed;

  /// Notes which link, if any, a press landed on: a long press or a
  /// right-click on it then offers to copy it.
  void _pointerDown(PointerDownEvent event) {
    _pressed = null;
    RenderParagraph? paragraph;
    void find(RenderObject node) {
      if (paragraph != null) return;
      if (node is RenderParagraph) {
        paragraph = node;
      } else {
        node.visitChildren(find);
      }
    }

    if (_text.currentContext?.findRenderObject() case final root?) find(root);
    if (paragraph case final paragraph?) {
      final at = paragraph.globalToLocal(event.position);
      if (!(Offset.zero & paragraph.size).contains(at)) return;
      final span = paragraph.text.getSpanForPosition(paragraph.getPositionForOffset(at));
      if (span != null) _pressed = _links[span];
    }
  }

  Widget _menu(BuildContext context, SelectableRegionState region) {
    final link = _pressed;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: region.contextMenuAnchors,
      buttonItems: [
        if (link != null)
          ContextMenuButtonItem(
            label: 'Copy link',
            onPressed: () {
              region.hideToolbar();
              region.clearSelection();
              unawaited(copyText(this.context, '$link', 'Link copied.'));
            },
          ),
        ...region.contextMenuButtonItems,
      ],
    );
  }

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    _links = Expando<Uri>();
    final text = Theme.of(context).textTheme;
    final base = text.bodyMedium!.copyWith(color: _p.fg, height: 1.6);
    final source = widget.html.trim();
    if (source.isEmpty) {
      return Text('No show notes.', style: base.copyWith(color: _p.fgSoft));
    }
    final looksHtml = RegExp(r'<[a-zA-Z][^>]*>').hasMatch(source);
    final fragment = looksHtml ? html.parseFragment(source) : null;
    final spans = <InlineSpan>[];
    if (fragment == null) {
      _inline(source, base, spans);
    } else {
      _walk(fragment.nodes, base, spans);
    }
    // Trim the blank lines blocks leave at the ends.
    while (spans.isNotEmpty && spans.last is TextSpan && ((spans.last as TextSpan).text?.trim().isEmpty ?? false)) {
      spans.removeLast();
    }
    return SelectionArea(
      contextMenuBuilder: _menu,
      child: Listener(
        onPointerDown: _pointerDown,
        child: Text.rich(key: _text, TextSpan(children: spans, style: base)),
      ),
    );
  }

  static const _blocks = {'p', 'div', 'br', 'li', 'ul', 'ol', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'section', 'tr'};

  void _walk(List<dom.Node> nodes, TextStyle style, List<InlineSpan> out) {
    for (final node in nodes) {
      switch (node) {
        case dom.Text():
          _inline(node.text.replaceAll(RegExp(r'\s+'), ' '), style, out);
        case dom.Element(localName: 'script' || 'style' || 'img' || 'iframe'):
          break;
        case dom.Element(localName: 'br'):
          out.add(const TextSpan(text: '\n'));
        case dom.Element(localName: final name?):
          final block = _blocks.contains(name);
          if (block && out.isNotEmpty && !_endsWithBreak(out)) out.add(const TextSpan(text: '\n'));
          if (name == 'li') out.add(const TextSpan(text: '•  '));
          var child = style;
          if (name == 'b' || name == 'strong' || name.startsWith('h')) child = child.copyWith(fontWeight: FontWeight.w600);
          if (name == 'i' || name == 'em') child = child.copyWith(fontStyle: FontStyle.italic);
          final href = name == 'a' ? node.attributes['href'] : null;
          if (href != null) {
            final url = Uri.tryParse(href.trim());
            if (url != null && url.hasScheme) {
              final label = node.text.replaceAll(RegExp(r'\s+'), ' ');
              out.add(_link(label.trim().isEmpty ? href : label, url, child));
              continue;
            }
          }
          _walk(node.nodes, child, out);
          if (block && name != 'li') out.add(const TextSpan(text: '\n'));
          if (name == 'li') out.add(const TextSpan(text: '\n'));
        default:
          break;
      }
    }
  }

  bool _endsWithBreak(List<InlineSpan> out) => out.last is TextSpan && ((out.last as TextSpan).text?.endsWith('\n') ?? false);

  /// A link: Apple Podcasts and YouTube ones open here, the rest in the
  /// browser.
  TextSpan _link(String label, Uri url, TextStyle style) {
    final color = _p.link;
    // A long press copies, never opens: when the selection's own long press
    // takes the gesture, its menu offers Copy link (_menu); when it doesn't,
    // a held press lets go here.
    DateTime? down;
    final r = TapGestureRecognizer()
      ..onTapDown = ((_) => down = DateTime.now())
      ..onTapUp = ((_) {
        if (down != null && DateTime.now().difference(down!) >= kLongPressTimeout) {
          unawaited(copyText(context, '$url', 'Link copied.'));
        } else {
          unawaited(openWebLink(context, url));
        }
      });
    _recognizers.add(r);
    final span = TextSpan(
      text: label,
      style: style.copyWith(color: color, decoration: TextDecoration.underline, decorationColor: color.withValues(alpha: 0.4)),
      recognizer: r,
      mouseCursor: SystemMouseCursors.click,
    );
    _links[span] = url;
    return span;
  }

  /// Plain text, with web addresses made into links and timestamps into
  /// seek links.
  void _inline(String value, TextStyle style, List<InlineSpan> out) {
    var at = 0;
    for (final m in _webAddress.allMatches(value)) {
      var address = m[0]!;
      // Sentence punctuation after an address isn't part of it; a closing
      // bracket is only when the address opened one.
      while (address.isNotEmpty) {
        final last = address[address.length - 1];
        final unopened = last == ')' && '('.allMatches(address).length < ')'.allMatches(address).length;
        if (!(unopened || '.,;:!?\'"’”»>'.contains(last))) break;
        address = address.substring(0, address.length - 1);
      }
      final url = Uri.tryParse(address.startsWith(RegExp('https?://', caseSensitive: false)) ? address : 'https://$address');
      if (url == null || url.host.isEmpty) continue;
      if (m.start > at) _timestamps(value.substring(at, m.start), style, out);
      out.add(_link(address, url, style));
      at = m.start + address.length;
    }
    if (at < value.length) _timestamps(value.substring(at), style, out);
  }

  /// Plain text, with timestamps made into seek links.
  void _timestamps(String value, TextStyle style, List<InlineSpan> out) {
    final episode = widget.episode;
    if (episode == null) {
      out.add(TextSpan(text: value, style: style));
      return;
    }
    var at = 0;
    for (final m in _timestamp.allMatches(value)) {
      if (m.start > at) out.add(TextSpan(text: value.substring(at, m.start), style: style));
      final position = Duration(
        hours: int.tryParse(m.group(1) ?? '') ?? 0,
        minutes: int.parse(m.group(2)!),
        seconds: int.parse(m.group(3)!),
      );
      final r = TapGestureRecognizer()..onTap = () => unawaited(_seek(episode, position));
      _recognizers.add(r);
      out.add(TextSpan(
        text: m.group(0),
        style: style.copyWith(
          color: _p.link,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
        recognizer: r,
        mouseCursor: SystemMouseCursors.click,
      ));
      at = m.end;
    }
    if (at < value.length) out.add(TextSpan(text: value.substring(at), style: style));
  }

  Future<void> _seek(PodcastEpisode episode, Duration position) async {
    final player = Services.of(context).player;
    if (!player.holds(episode) && !await startEpisode(context, episode)) return;
    await player.seek(position);
    if (!player.playing) await player.play();
  }
}

/// Copies [value] and says so.
Future<void> copyText(BuildContext context, String value, String said) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) tell(context, said);
}
