// What Share opens, for a show (podcast, YouTube channel, playlist, or a
// podcast of the listener's own) or an episode, chapter, or quote picked from
// its transcript (transcript_view.dart): a compact local header for what's
// being shared, then what the link does (start timestamp, uploaded audio, or
// Public visibility for a podcast of the listener's own), then Share and Copy
// link, and every source/RSS action (Copy RSS feed link, Get RSS feed, Copy
// YouTube link, Open on YouTube, Open website / listenjar.com). Get RSS feed,
// and the first upload's progress, open the show's RSS feed sheet
// (rss_sheet.dart).
// A quote whose words are timed can go as a video of its own instead, made
// here (quote_video.dart), for stories and posts that play a video in place.
//
// A YouTube video plays on its page for anyone once its audio is in
// someone's Cloud; on an RSS plan, turning Upload its audio on puts it in the
// listener's, alone, at once (feeds.dart). Until it's up, the page
// opens the web app.
//
// YouTube turns some of listenjar.com's data centres away from some videos'
// captions, and a chat fetches the picture from anywhere: so the sheet first
// hands listenjar.com the signed address of the caption track the quote came
// from, for it to read the words back from YouTube (apps/web captions.ts).
import 'dart:async';
import 'dart:convert';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'addresses.dart' show sharedEpisodeAddress, sharedShowAddress, showAddress;
import 'backend/api.dart' show Feed, FeedVisibility, SourceKind;
import 'chapters.dart' show Chapter;
import 'cloud.dart' show failure, feedStatus;
import 'cloud_shows.dart' show feedOf;
import 'config.dart' show currentConfig;
import 'library.dart';
import 'links.dart' show ChannelTab, QuoteSpan, hostedAddress, shareUrl, youTubeVideoUrl;
import 'log.dart';
import 'marks.dart';
import 'plans.dart' show PlansFrom, hasCloud, isPaid, showPlans;
import 'rss_sheet.dart' show showRssSheet;
import 'quote_video.dart';
import 'sync.dart' show FeedPhase, FeedSync, PlanLimit;
import 'theme.dart' as brand;
import 'ui.dart';

final _log = Logger('share');

/// A quote picked in a transcript: its words, and from a YouTube video's
/// captions the [span] they're said over and the caption [track], for the
/// link to name them by (links.dart), and the track's signed address
/// ([source]) for listenjar.com to read them back from; and as its video
/// says it, from its timed words ([clip]).
typedef SharedQuote = ({String text, QuoteSpan? span, String? track, String? source, QuoteClip? clip});

/// The most a quote's card holds; a longer one still copies.
const quoteMax = 280;

bool quoteTooLong(String text) => text.length > quoteMax;

/// From here into an episode, sharing names where it starts.
const _startAtFrom = Duration(minutes: 1);

/// Opens the sheet to share [episode], [at] a moment of it, with a [quote]
/// from it or from the start of a [chapter]. An episode with no page for
/// others to open shares its own link at once.
Future<void> showShareSheet(BuildContext context, PodcastEpisode episode, {Duration? at, SharedQuote? quote, Chapter? chapter}) async {
  final s = Services.of(context);
  final show = s.library.podcast(episode.podcastId);
  if (sharedEpisodeAddress(context, episode, show) == null) {
    if (episodeUrl(episode) case final url?) await shareLink(context, url, title: episode.title);
    return;
  }
  return presentWhiteSheet(context, _ShareSheet(episode: episode, at: chapter?.start ?? at, quote: quote, chapter: chapter, outer: context));
}

/// Whether [show] (or [feed]) has anything to open the Share dialog for: a
/// shareable listenjar.com page, a podcast of the listener's own whose page
/// can be made public, or an external link.
bool canShareShow(BuildContext context, {Podcast? show, Feed? feed, ChannelTab? tab}) {
  final own = show?.isOwn ?? feed?.source == null;
  if (own) return feed != null || (show != null && sharedShowAddress(context, show) != null);
  if (show != null && sharedShowAddress(context, show, tab: tab) != null) return true;
  if (_showExternalLink(show, feed, tab) != null) return true;
  if (feed != null && feed.inCloud && feed.rssUrl != null) return true;
  if (show != null && show.kind == PodcastKind.rss && feed == null && !show.feedUrl.startsWith('listenjar:public/')) return true;
  return false;
}

/// Opens the Share dialog for a show (podcast, YouTube channel or playlist, or
/// a podcast of the listener's own).
Future<void> showShowShareSheet(BuildContext context, {Podcast? show, Feed? feed, ChannelTab? tab}) {
  assert(show != null || feed != null);
  return presentWhiteSheet(context, _ShowShareSheet(show: show, feed: feed, tab: tab, outer: context));
}

/// Opens [sheet] on white: a dialog on a wide window, else a sheet from the
/// bottom.
Future<void> presentWhiteSheet(BuildContext context, Widget sheet) {
  if (MediaQuery.sizeOf(context).width >= 760) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: brand.Surface.of(context).sheet,
        surfaceTintColor: brand.Surface.of(context).sheet,
        insetPadding: const EdgeInsets.all(24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: SingleChildScrollView(padding: const EdgeInsets.only(top: 12), child: sheet),
        ),
      ),
    );
  }
  return showSheet(context, (context) => SingleChildScrollView(child: sheet), maxWidth: 520);
}

bool _isYouTubeUrl(String? url) => switch (Uri.tryParse(url ?? '')?.host) {
  final host? => host == 'youtu.be' || host == 'youtube.com' || host.endsWith('.youtube.com'),
  null => false,
};

/// The show's external link: YouTube (preserving a non-Videos channel tab) or
/// a classic podcast's website; null when none is valid.
String? _showExternalLink(Podcast? show, Feed? feed, ChannelTab? tab) {
  if (show?.source case final source?) {
    if (source.kind == SourceKind.channel && tab != null && tab != ChannelTab.videos) {
      return '${source.url}/${tab.slug}';
    }
    return source.url;
  }
  final link = feed?.source?.url ?? show?.link;
  return link != null && (Uri.tryParse(link)?.hasScheme ?? false) ? link : null;
}

/// Where [episode]'s audio is, for the page its link opens.
enum _Plays {
  /// Not known yet.
  asking,

  /// Stored, in the listener's Cloud or anyone's: on the page.
  onPage,

  /// In the listener's Cloud, its audio not up yet: on the page once it is.
  uploading,

  /// The listener's plan has the Cloud: on the page once it's up.
  canUpload,

  /// In the web app, for now.
  inWebApp,
}

/// Where a quote's video is.
enum _Video { offered, making, failed }

final class _ShareSheet extends StatefulWidget {
  const _ShareSheet({required this.episode, required this.at, required this.quote, required this.chapter, required this.outer});
  final PodcastEpisode episode;
  final Duration? at;
  final SharedQuote? quote;

  /// The chapter shared: the link opens at its start, and listenjar.com
  /// names it for a YouTube video.
  final Chapter? chapter;

  /// Where the sheet was opened from, which outlives it: what the upload
  /// says goes there.
  final BuildContext outer;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

final class _ShareSheetState extends State<_ShareSheet> {
  late final Services _s = Services.of(context);
  late final Podcast? _show = _s.library.podcast(widget.episode.podcastId);
  late bool _startAt = (widget.at ?? Duration.zero) >= _startAtFrom;
  /// Upload its audio is on: the video is going in the listener's Cloud.
  bool _adding = false;
  _Plays _plays = _Plays.asking;

  /// The feed of the listener's Cloud the video is in: the video's own, or
  /// its show's.
  Feed? _cloudFeed;
  final _token = CancellationToken();

  _Video _videoState = _Video.offered;

  /// How far the quote's video has got, from 0 to 1.
  final _made = ValueNotifier<double>(0);

  /// Stops the video being made; closing the sheet stops it too.
  CancellationToken? _making;

  String? get _video => switch (widget.episode.videoId) {
    final id? when _show?.fromYouTube ?? false => id,
    _ => null,
  };

  /// The moment the link opens at: a chapter's start, a quote's, or
  /// [_ShareSheet.at] when the listener keeps it.
  Duration? get _moment => widget.chapter?.start ?? (widget.quote?.span == null && _startAt ? widget.at : null);

  String get _address => sharedEpisodeAddress(
    context,
    widget.episode,
    _show,
    startAt: widget.quote?.span == null ? (widget.quote == null ? _moment : widget.at) : null,
    quote: widget.quote?.span,
    track: widget.quote?.track,
  )!;

  /// The video on YouTube, from the moment the link opens at; null for an
  /// episode that isn't one.
  String? get _youTube {
    final video = widget.episode.videoId;
    if (video == null) return null;
    final quote = widget.quote;
    final at = quote?.span?.from ?? (quote == null ? _moment : widget.at);
    return at == null || at.inSeconds <= 0 ? youTubeVideoUrl(video) : '${youTubeVideoUrl(video)}&t=${at.inSeconds}';
  }

  /// listenjar.com has the quote's captions (or won't, after a while); null
  /// when there's nothing to hand over.
  Future<void>? _captions;

  @override
  void initState() {
    super.initState();
    _s.feeds.addListener(_synced);
    unawaited(_ask());
    _captions = _handOver();
  }

  /// Hands listenjar.com the signed address of the caption track [quote]
  /// came from, so it reads the words from YouTube wherever a chat asks for
  /// the link's picture; one too old for YouTube is asked for again, once.
  /// The link works without it, showing the moment instead.
  Future<void>? _handOver() {
    final quote = widget.quote;
    final (track, source) = (quote?.track, quote?.source);
    final video = source == null ? null : Uri.tryParse(source)?.queryParameters['v'];
    if (quote?.span == null || track == null || source == null || video == null) return null;
    final youtube = _s.youtube;
    final token = _token;
    Future<int> send(String url) async => (await http
      .post(
        Uri.parse('${currentConfig().web.origin}/captions'),
        headers: const {'content-type': 'text/plain'},
        body: jsonEncode({'video': video, 'track': track, 'url': url}),
      )
      .timeout(const Duration(seconds: 8))).statusCode;
    return () async {
      try {
        if (await send(source) != 410) return;
        final session = await youtube.session(token);
        final fresh = (await session.captions(video, token, fresh: true)).tracks.where((t) => t.vss_id == track).firstOrNull;
        if (fresh != null) await send(fresh.base_url);
      } catch (e) {
        _log.fine('the captions of $video for its link', e);
      }
    }();
  }

  /// Once listenjar.com has the quote's captions, or a few seconds on: what
  /// the link's picture shows when a chat first asks is what it keeps.
  Future<void> _ready() async {
    await _captions?.timeout(const Duration(seconds: 6), onTimeout: () {});
  }

  @override
  void dispose() {
    _s.feeds.removeListener(_synced);
    _token.cancel();
    _making?.cancel();
    _made.dispose();
    super.dispose();
  }

  /// Where the video's audio is: the page plays it only once it's stored,
  /// in anyone's Cloud, not as soon as it's in the listener's.
  Future<void> _ask() async {
    final video = _video;
    if (video == null) return setState(() => _plays = _Plays.onPage);
    final url = youTubeVideoUrl(video);
    final feed = _s.feeds.cloud.where((f) => f.source?.url == url || (f.source?.url != null && f.source?.url == _show?.source?.url)).firstOrNull;
    final cloud = hasCloud(_s.account.user);
    final stored = await _s.stored.of(url, _token);
    if (!mounted) return;
    setState(() {
      _cloudFeed = feed;
      _plays = stored != null
        ? _Plays.onPage
        : feed != null
        ? _Plays.uploading
        : cloud
        ? _Plays.canUpload
        : _Plays.inWebApp;
    });
  }

  /// The sync went on: what it's doing shows, and once the video's feed is
  /// up to date its audio may be up.
  void _synced() {
    final feed = _cloudFeed;
    if (!mounted || _plays != _Plays.uploading || feed == null) return;
    if (_s.feeds.statusOf(feed)?.phase == FeedPhase.upToDate) {
      unawaited(_ask());
    } else {
      setState(() {});
    }
  }

  /// Puts the video in the listener's Cloud, alone, as Upload its audio goes
  /// on: the sync uploads it from here (sync.dart), and the row follows it.
  /// It goes on if the sheet closes; sharing doesn't wait for it.
  Future<void> _uploadToCloud() async {
    final video = _video;
    if (video == null || _plays != _Plays.canUpload || _adding) return;
    setState(() => _adding = true);
    final outer = widget.outer;
    try {
      final feed = await _s.feeds.add(youTubeVideoUrl(video), TimeoutCancellationToken(const Duration(minutes: 1)));
      if (!mounted) return;
      setState(() {
        _adding = false;
        _cloudFeed = feed;
        _plays = _Plays.uploading;
      });
    } catch (e) {
      if (mounted) setState(() => _adding = false);
      if (!outer.mounted) return;
      if (e is PlanLimit) {
        tell(outer, e.storageFull ? 'Your storage is full, so the link opens the web app.' : e.message);
      } else {
        tell(outer, 'It didn’t upload, so the link opens the web app.', error: e);
      }
    }
  }

  Future<void> _share(BuildContext button) async {
    final address = _address;
    final title = widget.episode.title;
    await _ready();
    if (!mounted) return;
    Navigator.of(context).pop();
    await shareLink(button.mounted ? button : widget.outer, shareUrl(address), title: title);
  }

  Future<void> _copy() async {
    final address = _address;
    final outer = widget.outer;
    await _ready();
    if (!mounted || !outer.mounted) return;
    Navigator.of(context).pop();
    unawaited(copyText(outer, shareUrl(address), 'Link copied.'));
  }

  /// Copies [url] without touching Cloud.
  void _copyExternal(String url, String said) {
    final outer = widget.outer;
    Navigator.of(context).pop();
    if (outer.mounted) unawaited(copyText(outer, url, said));
  }

  /// Makes the quote's video, then hands it to the system's share menu from
  /// where [button] is; the sheet stays open while it's made.
  Future<void> _shareVideo(BuildContext button, QuoteClip clip) async {
    final token = _making = CancellationToken();
    setState(() => _videoState = _Video.making);
    _made.value = 0;
    try {
      final video = await makeQuoteVideo(
        episode: widget.episode,
        show: _show,
        clip: clip,
        player: _s.player,
        progress: (done) => _made.value = done,
        token: token,
      );
      if (!mounted) return;
      final box = button.mounted ? button.findRenderObject() as RenderBox? : null;
      final origin = box == null || !box.hasSize ? null : box.localToGlobal(Offset.zero) & box.size;
      Navigator.of(context).pop();
      await shareVideo(video, title: widget.episode.title, origin: origin);
    } on CancelledException {
      if (mounted) setState(() => _videoState = _Video.offered);
    } catch (e, stack) {
      _log.warning('the video of a quote of “${widget.episode.title}”', e, stack);
      if (mounted) setState(() => _videoState = _Video.failed);
    } finally {
      // What it held to read the sound from goes too.
      token.cancel();
      if (identical(_making, token)) _making = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final quote = widget.quote;
    final chapter = widget.chapter;
    final at = widget.at;
    final youTube = _youTube;
    final title = chapter != null
      ? 'Share chapter'
      : quote != null
      ? 'Share quote'
      : (_show?.isYouTube ?? false)
      ? 'Share video'
      : 'Share episode';
    final secondary = <({Glyph glyph, String label, VoidCallback onTap})>[
      if (youTube != null)
        (glyph: Glyphs.link, label: 'Copy YouTube link', onTap: () => _copyExternal(youTube, 'YouTube link copied.')),
    ];
    final hasStart = quote == null && chapter == null && at != null && at.inSeconds >= 5;
    final hasOptions = hasStart || _video != null;
    final showLabel = switch (_show) {
      final show? when show.title.isNotEmpty && show.title != widget.episode.title => show.title,
      final show? when show.author.isNotEmpty && show.author != widget.episode.title => show.author,
      _ => null,
    };
    return _SheetFrame(
      title: title,
      secondary: secondary,
      children: [
        const SizedBox(height: 12),
        if (quote != null)
          _QuotePreview(
            text: quote.text,
            source: [widget.episode.title, ?showLabel].join(' · '),
          )
        else
          _Preview(
            artworkUrl: widget.episode.artworkUrl ?? _show?.artworkUrl,
            fallbackUrl: _show?.artworkUrl,
            title: chapter?.title ?? widget.episode.title,
            subtitle: chapter != null ? widget.episode.title : showLabel,
          ),
        if (chapter != null && _video == null && chapter.start.inSeconds > 0) ...[
          const SizedBox(height: 10),
          Text(
            'Its chapters stay in the app, so the link opens at ${formatClock(chapter.start)}.',
            style: text.bodySmall!.copyWith(color: p.fgSoft),
          ),
        ],
        if (quote != null && quote.span == null && at != null) ...[
          const SizedBox(height: 10),
          Text(
            'This transcript stays in the app, so the link opens at ${formatClock(at)}.',
            style: text.bodySmall!.copyWith(color: p.fgSoft),
          ),
        ],
        if (hasOptions) ...[
          const SizedBox(height: 10),
          if (hasStart)
            _Row(
              glyph: Glyphs.clock,
              title: 'Start at ${formatClock(at)}',
              trailing: _toggle(_startAt, (on) => setState(() => _startAt = on)),
              onTap: () => setState(() => _startAt = !_startAt),
            ),
          if (_video != null) _cloudRow(context),
        ],
        const SizedBox(height: 14),
        _PrimaryButtons(
          onShare: (button) => unawaited(_share(button)),
          onCopy: () => unawaited(_copy()),
        ),
        if (quote != null) ...[
          const SizedBox(height: 8),
          _videoLine(context, quote),
        ],
      ],
    );
  }

  /// The quote as a video: offered, being made, failed, or not made here
  /// and why. One line, under the link's buttons.
  Widget _videoLine(BuildContext context, SharedQuote quote) {
    final p = brand.Surface.of(context);
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft);
    final clip = quote.clip;
    final refused = quoteVideoRefused(clip);
    Widget line(List<Widget> children) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 44),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: children),
    );
    if (refused != null || clip == null) {
      return line([Flexible(child: Text(refused ?? '', style: soft, textAlign: TextAlign.center))]);
    }
    return switch (_videoState) {
      _Video.offered => line([
        Builder(
          builder: (button) => TextButton.icon(
            onPressed: () => unawaited(_shareVideo(button, clip)),
            style: _small(context),
            icon: const GlyphIcon(Glyphs.video, size: 18),
            label: const Text('Share as video'),
          ),
        ),
        Text(formatClock(clip.to - clip.from), style: soft.copyWith(fontFeatures: const [FontFeature.tabularFigures()])),
      ]),
      _Video.making => line([
        ValueListenableBuilder(
          valueListenable: _made,
          builder: (context, done, _) => Text(
            'Making the video… ${(done * 100).floor()}%',
            style: soft.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
          ),
        ),
        const SizedBox(width: 4),
        TextButton(onPressed: () => _making?.cancel(), style: _small(context), child: const Text('Cancel')),
      ]),
      _Video.failed => line([
        Flexible(child: Text('The video didn’t get made.', style: soft)),
        const SizedBox(width: 4),
        Builder(
          builder: (button) => TextButton(
            onPressed: () => unawaited(_shareVideo(button, clip)),
            style: _small(context),
            child: const Text('Try again'),
          ),
        ),
      ]),
    };
  }

  ButtonStyle _small(BuildContext context) {
    final p = brand.Surface.of(context);
    return TextButton.styleFrom(
      foregroundColor: p.link,
      minimumSize: const Size(44, 44),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600),
    );
  }

  Widget _toggle(bool value, ValueChanged<bool>? onChanged) => _switch(value, onChanged);

  /// What the link's page does with the episode's audio.
  Widget _cloudRow(BuildContext context) => switch (_plays) {
    _Plays.asking => const _Row(glyph: Glyphs.upload, title: 'Checking where it plays…'),
    _Plays.onPage => _Row(glyph: Glyphs.globe, title: 'Plays on the page for anyone', tint: brand.Surface.of(context).link),
    _Plays.uploading => switch (_s.feeds.statusOf(_cloudFeed!)) {
      // Failed, or done without it: YouTube wouldn't give it up.
      final FeedSync sync when sync.phase == FeedPhase.failed || sync.phase == FeedPhase.upToDate && sync.skipped > 0 => _Row(
        glyph: Glyphs.upload,
        tint: brand.Surface.of(context).danger,
        title: 'Not uploaded yet',
        body: '${feedStatus(_cloudFeed!, sync).$1}\nUntil it’s up, the link opens the web app.',
      ),
      FeedSync(phase: FeedPhase.syncing, :final stage?, :final fraction?) => _Row(
        glyph: Glyphs.upload,
        title: 'Uploading its audio',
        body: '$stage ${(fraction * 100).floor()}%. Until it’s up, the link opens the web app.',
      ),
      _ => const _Row(glyph: Glyphs.upload, title: 'Uploading its audio', body: 'Until it’s up, the link opens the web app.'),
    },
    _Plays.canUpload => _Row(
      glyph: Glyphs.upload,
      tint: _adding ? brand.Surface.of(context).link : null,
      title: 'Upload its audio',
      body: _adding ? 'Uploads from here, then it plays on the page for anyone.' : 'Until it’s uploaded, the link opens the web app.',
      trailing: _toggle(_adding, (on) {
        if (on) unawaited(_uploadToCloud());
      }),
      onTap: () => unawaited(_uploadToCloud()),
    ),
    _Plays.inWebApp => _Row(
      glyph: Glyphs.globe,
      title: 'Plays in the Listenjar web app',
      body: 'With an RSS plan, it plays right on the page.',
      trailing: TextButton(
        onPressed: () => unawaited(showPlans(context, from: PlansFrom.share, title: 'Share episodes that play on the page', cloud: true)),
        style: _small(context),
        child: const Text('Plans'),
      ),
    ),
  };
}

Widget _switch(bool value, ValueChanged<bool>? onChanged) => Switch.adaptive(
  value: value,
  onChanged: onChanged,
  activeTrackColor: brand.accent,
  activeThumbColor: brand.white,
);

/// The Share dialog for a show: podcast, YouTube channel or playlist, or a
/// podcast of the listener's own (whose Public/Private setting lives here).
final class _ShowShareSheet extends StatefulWidget {
  const _ShowShareSheet({required this.show, required this.feed, required this.tab, required this.outer});
  final Podcast? show;
  final Feed? feed;
  final ChannelTab? tab;
  final BuildContext outer;

  @override
  State<_ShowShareSheet> createState() => _ShowShareSheetState();
}

final class _ShowShareSheetState extends State<_ShowShareSheet> {
  late final Services _s = Services.of(context);
  bool _changingVisibility = false;
  String? _visibilityError;

  String? get _feedId => widget.feed?.id ?? widget.show?.cloudFeedId;

  Feed? _liveFeed() {
    if (widget.show case final show?) {
      if (feedOf(_s.feeds, show) case final live?) return live;
    }
    final id = _feedId;
    if (id == null) return widget.feed;
    return _s.feeds.feeds.where((f) => f.id == id).firstOrNull ?? widget.feed;
  }

  Future<void> _setVisibility(Feed feed, bool makePublic) async {
    if (_changingVisibility) return;
    setState(() {
      _changingVisibility = true;
      _visibilityError = null;
    });
    try {
      await _s.feeds.setVisibility(feed, makePublic ? FeedVisibility.public : FeedVisibility.private);
    } catch (e) {
      if (mounted) {
        setState(() => _visibilityError = failure('Couldn’t change who can see it', e, other: 'Try again.'));
      }
    } finally {
      if (mounted) setState(() => _changingVisibility = false);
    }
  }

  Future<void> _share(BuildContext button, String url, String title) async {
    Navigator.of(context).pop();
    await shareLink(button.mounted ? button : widget.outer, url, title: title);
  }

  void _copy(String url, String said) {
    final outer = widget.outer;
    Navigator.of(context).pop();
    if (outer.mounted) unawaited(copyText(outer, url, said));
  }

  void _open(String url) {
    Navigator.of(context).pop();
    unawaited(launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication));
  }

  void _rssSheet(Podcast show) {
    final outer = widget.outer;
    Navigator.of(context).pop();
    if (outer.mounted) unawaited(showRssSheet(outer, show));
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: Listenable.merge([_s.feeds, _s.account]),
      builder: (context, _) {
        final show = widget.show;
        final feed = _liveFeed();
        final own = show?.isOwn ?? feed?.source == null;
        final public = feed?.visibility == FeedVisibility.public;
        final name = show?.title ?? feed?.title ?? '';
        final sheetTitle = own
          ? 'Share podcast'
          : (show?.isChannel ?? false)
          ? 'Share channel'
          : show?.source?.kind == SourceKind.playlist
          ? 'Share playlist'
          : 'Share podcast';

        final String? pageUrl;
        if (own) {
          if (public) {
            final address = show != null
              ? showAddress(show)
              : feed != null
              ? hostedAddress(feed.id, feed.title)
              : null;
            pageUrl = feed?.pageUrl ?? (address == null ? null : shareUrl(address));
          } else {
            pageUrl = null;
          }
        } else {
          final address = show == null ? null : sharedShowAddress(context, show, tab: widget.tab);
          pageUrl = address == null ? null : shareUrl(address);
        }
        final subtitle = own && !public
          ? 'Private podcast'
          : (show?.isChannel ?? false)
          ? 'YouTube channel'
          : (show?.author.isNotEmpty ?? false) && show!.author != name
          ? show.author
          : show?.source?.kind == SourceKind.playlist
          ? 'YouTube playlist'
          : 'Podcast';

        final external = own ? null : _showExternalLink(show, feed, widget.tab);
        final isYouTube = !own && (_isYouTubeUrl(external) || feed?.source != null || (show?.fromYouTube ?? false));
        final classicRss = !own && show != null && show.kind == PodcastKind.rss && feed == null && !show.feedUrl.startsWith('listenjar:public/')
          ? show.feedUrl
          : null;
        final inCloud = feed != null && feed.inCloud;
        final cloudRss = inCloud ? feed.rssUrl : null;
        // On Local YouTube, a YouTube show's RSS sheet offers an RSS plan.
        final canPutInCloud =
          !inCloud &&
          show != null &&
          show.followed &&
          (own ? feed != null && hasCloud(_s.account.user) : show.kind == PodcastKind.youtubeFeed && isPaid(_s.account.user));
        final uploading = inCloud && cloudRss == null ? _s.feeds.statusOf(feed)?.fraction : null;

        final secondary = <({Glyph glyph, String label, VoidCallback? onTap})>[
          if (cloudRss != null)
            (
              glyph: Glyphs.feed,
              label: 'Copy RSS feed link',
              onTap: () => _copy(cloudRss, 'RSS feed link copied. Add it to your podcast app as a podcast by URL.'),
            )
          else if (inCloud && show != null)
            (
              glyph: Glyphs.feed,
              label: ['Uploading the first episode', if (uploading != null) '${(uploading * 100).floor()}%'].join(' · '),
              onTap: () => _rssSheet(show),
            )
          else if (canPutInCloud)
            (glyph: Glyphs.feed, label: 'Get RSS feed', onTap: () => _rssSheet(show)),
          if (isYouTube && external != null) ...[
            (glyph: Glyphs.link, label: 'Copy YouTube link', onTap: () => _copy(external, 'YouTube link copied.')),
            (glyph: Glyphs.external, label: 'Open on YouTube', onTap: () => _open(external)),
          ] else if (!own) ...[
            if (classicRss != null)
              (glyph: Glyphs.feed, label: 'Copy RSS feed link', onTap: () => _copy(classicRss, 'RSS feed link copied.')),
            if (external != null)
              (glyph: Glyphs.external, label: 'Open website', onTap: () => _open(external)),
          ] else if (own && public && pageUrl != null)
            (glyph: Glyphs.external, label: 'Open on listenjar.com', onTap: () => _open(pageUrl!)),
        ];

        return _SheetFrame(
          title: sheetTitle,
          secondary: secondary,
          children: [
            if (name.isNotEmpty) ...[
              const SizedBox(height: 12),
              _Preview(
                artworkUrl: show?.artworkUrl ?? feed?.imageUrl,
                title: name,
                subtitle: subtitle,
              ),
            ],
            if (own && feed != null) ...[
              const SizedBox(height: 12),
              _Row(
                glyph: public ? Glyphs.globe : Glyphs.lock,
                tint: public ? p.link : null,
                title: 'Public on listenjar.com',
                body: public ? 'Anyone with the link can listen.' : 'Private. Turn on to share a page on listenjar.com.',
                trailing: _switch(public, _changingVisibility ? null : (on) => unawaited(_setVisibility(feed, on))),
                onTap: _changingVisibility ? null : () => unawaited(_setVisibility(feed, !public)),
              ),
              if (_visibilityError case final error?) ...[
                const SizedBox(height: 6),
                Text(error, style: text.bodySmall!.copyWith(color: p.danger)),
              ],
            ],
            if (pageUrl != null || own) ...[
              const SizedBox(height: 14),
              _PrimaryButtons(
                onShare: pageUrl == null ? null : (button) => unawaited(_share(button, pageUrl!, name)),
                onCopy: pageUrl == null ? null : () => _copy(pageUrl!, 'Page link copied.'),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Shared chrome for both episode and show Share dialogs: 24px content inset,
/// optional hairline divider, and adaptive secondary actions (side by side in
/// one 44pt row when there is room for two, full-width 48pt rows otherwise).
final class _SheetFrame extends StatelessWidget {
  const _SheetFrame({required this.title, required this.children, required this.secondary});
  final String title;
  final List<Widget> children;
  final List<({Glyph glyph, String label, VoidCallback? onTap})> secondary;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final scaled = MediaQuery.textScalerOf(context).scale(14) > 16;
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(top: 4, bottom: secondary.isEmpty ? 22 : 18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
              _SheetHeader(title: title),
              ...children,
            ]),
          ),
          if (secondary.isNotEmpty) ...[
            const SizedBox(height: 16),
            Divider(height: 1, indent: 24, endIndent: 24, color: p.line),
            const SizedBox(height: 10),
            LayoutBuilder(builder: (context, box) {
              if (secondary.length == 2 && !scaled && box.maxWidth >= 420) {
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Row(children: [
                    Expanded(
                      child: _ActionRow(
                        glyph: secondary[0].glyph,
                        label: secondary[0].label,
                        onTap: secondary[0].onTap,
                        centered: true,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: _ActionRow(
                        glyph: secondary[1].glyph,
                        label: secondary[1].label,
                        onTap: secondary[1].onTap,
                        centered: true,
                      ),
                    ),
                  ]),
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                  for (final action in secondary)
                    _ActionRow(glyph: action.glyph, label: action.label, onTap: action.onTap),
                ]),
              );
            }),
          ],
        ]),
      ),
    );
  }
}

/// The sheet's title, with a close button on wide dialogs.
final class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final text = Theme.of(context).textTheme;
    return Row(children: [
      Expanded(
        child: Text(
          title,
          style: text.titleLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w700, letterSpacing: -0.3),
        ),
      ),
      if (wide)
        Transform.translate(
          offset: const Offset(10, 0),
          child: IconButton(
            tooltip: 'Close',
            constraints: const BoxConstraints.tightFor(width: 44, height: 44),
            onPressed: () => Navigator.of(context).pop(),
            icon: GlyphIcon(Glyphs.close, size: 18, color: p.fgSoft),
          ),
        ),
    ]);
  }
}

/// The two main link actions: Share… (primary accent) and Copy link (quiet).
final class _PrimaryButtons extends StatelessWidget {
  const _PrimaryButtons({required this.onShare, required this.onCopy});
  final void Function(BuildContext button)? onShare;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Row(children: [
      Expanded(
        child: brand.accentShadow(
          enabled: onShare != null,
          child: Builder(
            builder: (button) => FilledButton.icon(
              autofocus: onShare != null,
              style: p.button(brand.Tone.accent),
              onPressed: onShare == null ? null : () => onShare!(button),
              icon: GlyphIcon(Glyphs.share, size: 18),
              label: const Text('Share…'),
            ),
          ),
        ),
      ),
      const SizedBox(width: 10),
      Expanded(
        child: TextButton.icon(
          style: p.button(brand.Tone.quiet),
          onPressed: onCopy,
          icon: const GlyphIcon(Glyphs.link, size: 18),
          label: const Text('Copy link'),
        ),
      ),
    ]);
  }
}

/// A secondary action button inside the Share dialog (44pt paired or 48pt full-width).
final class _ActionRow extends StatelessWidget {
  const _ActionRow({required this.glyph, required this.label, required this.onTap, this.centered = false});
  final Glyph glyph;
  final String label;
  final VoidCallback? onTap;
  final bool centered;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final rest = p.hover.withAlpha(0);
    return TextButton(
      onPressed: onTap,
      style: ButtonStyle(
        minimumSize: WidgetStatePropertyAll(Size(centered ? 0 : double.infinity, centered ? 44 : 48)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10, vertical: 10)),
        alignment: centered ? Alignment.center : Alignment.centerLeft,
        shape: WidgetStateProperty.resolveWith((states) => RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: states.contains(WidgetState.focused) ? brand.focusSide : brand.focusSideOff,
        )),
        backgroundColor: WidgetStateProperty.fromMap({
          WidgetState.disabled: rest,
          WidgetState.pressed: p.press,
          WidgetState.hovered | WidgetState.focused: p.hover,
          WidgetState.any: rest,
        }),
        foregroundColor: WidgetStateProperty.fromMap({
          WidgetState.disabled: p.fgSoft,
          WidgetState.any: p.fg,
        }),
        iconColor: WidgetStateProperty.fromMap({
          WidgetState.disabled: p.fgSoft,
          WidgetState.hovered | WidgetState.focused: p.link,
          WidgetState.any: p.fgSoft,
        }),
        overlayColor: WidgetStatePropertyAll(rest),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        animationDuration: brand.quick,
        textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.bodyMedium!.copyWith(
          fontSize: centered ? 14 : 15,
          fontWeight: FontWeight.w500,
          height: 1.2,
        )),
      ),
      child: Row(
        mainAxisSize: centered ? MainAxisSize.min : MainAxisSize.max,
        children: [
          GlyphIcon(glyph, size: 18),
          SizedBox(width: centered ? 8 : 12),
          if (centered)
            Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis))
          else
            Expanded(child: Text(label)),
        ],
      ),
    );
  }
}

/// A row of the sheet: a glyph, what it is, a line under it, its control.
final class _Row extends StatelessWidget {
  const _Row({required this.glyph, required this.title, this.body, this.trailing, this.onTap, this.tint});
  final Glyph glyph;
  final String title;
  final String? body;
  final Widget? trailing;
  final VoidCallback? onTap;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            GlyphIcon(glyph, size: 20, color: tint ?? p.fgSoft),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: text.bodyLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w600, fontSize: 15)),
                if (body case final body?) ...[
                  const SizedBox(height: 2),
                  Text(body, style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13)),
                ],
              ]),
            ),
            ?trailing,
          ]),
        ),
      ),
    );
  }
}

/// Compact local summary of the show, episode, or chapter being shared:
/// uses already-loaded local artwork with instant monogram fallback instead
/// of fetching an OG image over the network.
final class _Preview extends StatelessWidget {
  const _Preview({required this.artworkUrl, this.fallbackUrl, required this.title, this.subtitle});
  final String? artworkUrl;
  final String? fallbackUrl;
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    return Row(children: [
      Artwork(url: artworkUrl, fallbackUrl: fallbackUrl, title: title, size: 48, radius: 12),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: text.titleMedium!.copyWith(color: p.fg, fontSize: 15, fontWeight: FontWeight.w600, height: 1.25),
          ),
          if (subtitle case final subtitle? when subtitle.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13),
            ),
          ],
        ]),
      ),
    ]);
  }
}

/// Compact local preview for a shared transcript quote.
final class _QuotePreview extends StatelessWidget {
  const _QuotePreview({required this.text, required this.source});
  final String text;
  final String source;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final type = Theme.of(context).textTheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: p.well,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: p.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Text(
          '“$text”',
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: type.bodyMedium!.copyWith(color: p.fg, fontSize: 14.5, height: 1.4),
        ),
        if (source.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            source,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: type.bodySmall!.copyWith(color: p.fgSoft, fontSize: 12.5),
          ),
        ],
      ]),
    );
  }
}
