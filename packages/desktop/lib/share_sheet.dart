// What Share opens, for an episode or a quote picked from its transcript
// (transcript_view.dart): the picture a chat will show for the link, as it
// will show it, then what the link does, then Share and Copy link, and for a
// YouTube video its own link, from the same moment. What goes in a chat is
// the link alone: a friend reads the picture, not a block of text above it,
// so a quote is in the picture (listenjar.com reads its words back from the
// video's captions, by the seconds the link names). A quote whose words are
// timed can go as a video of its own instead, made here (quote_video.dart),
// for stories and posts that play a video in place.
//
// A YouTube video plays on its page for anyone once its audio is in
// someone's Cloud; on a plan with the Cloud, turning Upload to Cloud on puts
// it in the listener's, alone, at once (feeds.dart). Until it's up, the page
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

import 'addresses.dart' show sharedEpisodeAddress;
import 'backend/api.dart' show Feed;
import 'chapters.dart' show Chapter;
import 'cloud.dart' show feedStatus;
import 'config.dart' show currentConfig;
import 'library.dart';
import 'links.dart' show QuoteSpan, cardImageUrl, shareUrl, youTubeVideoUrl;
import 'log.dart';
import 'marks.dart';
import 'net_image.dart';
import 'plans.dart' show hasCloud, showPlans;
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
/// others to open (a podcast of the listener's own that isn't public) shares
/// its own link at once.
Future<void> showShareSheet(BuildContext context, PodcastEpisode episode, {Duration? at, SharedQuote? quote, Chapter? chapter}) async {
  final s = Services.of(context);
  final show = s.library.podcast(episode.podcastId);
  if (sharedEpisodeAddress(context, episode, show) == null) {
    if (episodeUrl(episode) case final url?) await shareLink(context, url, title: episode.title);
    return;
  }
  final sheet = _ShareSheet(episode: episode, at: chapter?.start ?? at, quote: quote, chapter: chapter, outer: context);
  if (MediaQuery.sizeOf(context).width >= 760) {
    return showDialog<void>(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: brand.paper,
        insetPadding: const EdgeInsets.all(40),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        // No drag handle above the title here, as the sheet has: the title
        // sits as far in from the top as from the sides.
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: SingleChildScrollView(padding: const EdgeInsets.only(top: 16), child: sheet),
        ),
      ),
    );
  }
  return showSheet(context, (context) => SingleChildScrollView(child: sheet), maxWidth: 560);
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
  /// Upload to Cloud is on: the video is going in the listener's Cloud.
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

  /// [_ready], once: what the card waits for.
  late final Future<void> _drawable;

  @override
  void initState() {
    super.initState();
    _s.feeds.addListener(_synced);
    unawaited(_ask());
    _captions = _handOver();
    _drawable = _ready();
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

  /// Puts the video in the listener's Cloud, alone, as Upload to Cloud goes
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
        tell(outer, e.storageFull ? 'Your Cloud is full, so the link opens the web app.' : e.message);
      } else {
        tell(outer, 'It didn’t go in your Cloud, so the link opens the web app.', e);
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

  /// Copies the video's own link: nothing goes in the Cloud for it.
  void _copyYouTube(String url) {
    final outer = widget.outer;
    Navigator.of(context).pop();
    if (outer.mounted) unawaited(copyText(outer, url, 'YouTube link copied.'));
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
    final text = Theme.of(context).textTheme;
    final quote = widget.quote;
    final chapter = widget.chapter;
    final at = widget.at;
    final youTube = _youTube;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Text(
            chapter != null ? 'Share chapter' : quote == null ? 'Share episode' : 'Share quote',
            style: text.titleLarge!.copyWith(color: brand.fg, fontWeight: FontWeight.w700, letterSpacing: -0.3),
          ),
          const SizedBox(height: 16),
          // Drawn once listenjar.com can read the quote, as a chat will see it.
          FutureBuilder<void>(
            future: _drawable,
            builder: (context, ready) => _Card(address: ready.connectionState == ConnectionState.done ? _address : null),
          ),
          if (chapter != null && _video == null && chapter.start.inSeconds > 0) ...[
            const SizedBox(height: 10),
            Text(
              'Its chapters stay in the app, so the picture shows ${formatClock(chapter.start)}.',
              style: text.bodySmall!.copyWith(color: brand.fgSoft),
            ),
          ],
          if (quote != null && quote.span == null && at != null) ...[
            const SizedBox(height: 10),
            Text(
              'This transcript stays in the app, so the picture shows ${formatClock(at)}.',
              style: text.bodySmall!.copyWith(color: brand.fgSoft),
            ),
          ],
          const SizedBox(height: 12),
          if (quote == null && chapter == null && at != null && at.inSeconds >= 5)
            _Row(
              glyph: Glyphs.clock,
              title: 'Start at ${formatClock(at)}',
              trailing: _toggle(_startAt, (on) => setState(() => _startAt = on)),
              onTap: () => setState(() => _startAt = !_startAt),
            ),
          if (_video != null) _cloudRow(context),
          const SizedBox(height: 20),
          Row(children: [
            Expanded(
              child: Builder(
                builder: (button) => FilledButton.icon(
                  autofocus: true,
                  style: brand.button(brand.Tone.accent),
                  onPressed: () => unawaited(_share(button)),
                  icon: GlyphIcon(Glyphs.share, size: 18),
                  label: const Text('Share…'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: TextButton.icon(
                style: brand.button(brand.Tone.quiet),
                onPressed: () => unawaited(_copy()),
                icon: const GlyphIcon(Glyphs.link, size: 18),
                label: const Text('Copy link'),
              ),
            ),
          ]),
          if (youTube != null) ...[
            const SizedBox(height: 10),
            Center(
              child: TextButton.icon(
                onPressed: () => _copyYouTube(youTube),
                style: _small(context),
                icon: const GlyphIcon(Glyphs.video, size: 18),
                label: const Text('Copy YouTube link'),
              ),
            ),
          ],
          if (quote != null) ...[
            SizedBox(height: youTube == null ? 10 : 0),
            _videoLine(context, quote),
          ],
        ]),
      ),
    );
  }

  /// The quote as a video: offered, being made, failed, or not made here
  /// and why. One line, under the link's buttons.
  Widget _videoLine(BuildContext context, SharedQuote quote) {
    final soft = Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.fgSoft);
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

  ButtonStyle _small(BuildContext context) => TextButton.styleFrom(
    foregroundColor: brand.accent,
    minimumSize: const Size(44, 44),
    padding: const EdgeInsets.symmetric(horizontal: 10),
    textStyle: Theme.of(context).textTheme.labelLarge!.copyWith(fontWeight: FontWeight.w600),
  );

  Widget _toggle(bool value, void Function(bool) onChanged) => Switch.adaptive(
    value: value,
    onChanged: onChanged,
    activeTrackColor: brand.accent,
    activeThumbColor: brand.white,
  );

  /// What the link's page does with the episode's audio.
  Widget _cloudRow(BuildContext context) => switch (_plays) {
    _Plays.asking => const _Row(glyph: Glyphs.cloud, title: 'Checking where it plays…'),
    _Plays.onPage => const _Row(glyph: Glyphs.cloudFilled, title: 'Plays on the page for anyone', tint: brand.accent),
    _Plays.uploading => switch (_s.feeds.statusOf(_cloudFeed!)) {
      // Failed, or done without it: YouTube wouldn't give it up.
      final FeedSync sync when sync.phase == FeedPhase.failed || sync.phase == FeedPhase.upToDate && sync.skipped > 0 => _Row(
        glyph: Glyphs.cloud,
        tint: brand.Surface.of(context).danger,
        title: 'Not in your Cloud yet',
        body: '${feedStatus(_cloudFeed!, sync).$1}\nUntil it’s up, the link opens the web app.',
      ),
      FeedSync(phase: FeedPhase.syncing, :final stage?, :final fraction?) => _Row(
        glyph: Glyphs.cloud,
        title: 'Uploading to your Cloud',
        body: '$stage ${(fraction * 100).floor()}%. Until it’s up, the link opens the web app.',
      ),
      _ => const _Row(glyph: Glyphs.cloud, title: 'Uploading to your Cloud', body: 'Until it’s up, the link opens the web app.'),
    },
    _Plays.canUpload => _Row(
      glyph: _adding ? Glyphs.cloudFilled : Glyphs.cloud,
      tint: _adding ? brand.accent : null,
      title: 'Upload to Cloud',
      body: _adding ? 'Uploads from here, then it plays on the page for anyone.' : 'Until it’s in a Cloud, the link opens the web app.',
      trailing: _toggle(_adding, (on) {
        if (on) unawaited(_uploadToCloud());
      }),
      onTap: () => unawaited(_uploadToCloud()),
    ),
    _Plays.inWebApp => _Row(
      glyph: Glyphs.cloud,
      title: 'Plays in the Listenjar web app',
      body: 'With Cloud, it plays right on the page.',
      trailing: TextButton(
        onPressed: () => unawaited(showPlans(context, title: 'Share episodes that play on the page', cloud: true)),
        style: _small(context),
        child: const Text('Plans'),
      ),
    ),
  };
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
    final text = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            GlyphIcon(glyph, size: 20, color: tint ?? brand.fgSoft),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(title, style: text.bodyLarge!.copyWith(color: brand.fg, fontWeight: FontWeight.w600, fontSize: 15)),
                if (body case final body?) ...[
                  const SizedBox(height: 2),
                  Text(body, style: text.bodySmall!.copyWith(color: brand.fgSoft, fontSize: 13)),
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

/// The link's picture, as a chat shows it: 1200 by 630, rounded. The last one
/// stays while the next loads, so turning Start at on and off doesn't
/// flash.
final class _Card extends StatelessWidget {
  const _Card({required this.address});

  /// Null until listenjar.com can draw it.
  final String? address;

  @override
  Widget build(BuildContext context) {
    final address = this.address;
    final url = address == null ? null : cardImageUrl(address, format: 'og');
    return AspectRatio(
      aspectRatio: 1200 / 630,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: brand.ink,
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [brand.shadowFloat],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: url == null
            ? const SizedBox.expand()
            : Image(
                image: netImage(url.toString(), cacheWidth: 1200),
                fit: BoxFit.cover,
                gaplessPlayback: true,
                semanticLabel: 'The picture the link shows',
                frameBuilder: (context, child, frame, sync) => AnimatedOpacity(
                  opacity: frame == null ? 0 : 1,
                  duration: sync ? Duration.zero : brand.quick,
                  child: child,
                ),
                errorBuilder: (context, error, stack) => Center(
                  child: Text('The picture didn’t load.', style: Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.snowSoft)),
                ),
              ),
        ),
      ),
    );
  }
}
