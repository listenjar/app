// A show's RSS feed, in a sheet of its own (DESIGN.md "RSS feed sheet"),
// opened by the RSS pill on the show's page (show_page.dart) and by Share
// (share_sheet.dart). On an RSS plan, before the show has one, it says what
// getting one does and how much of the storage is used, with Get RSS feed.
// While the first episode uploads, how far that has got stands where the
// link will be. Then: the link, a big Copy button and the Apple Podcasts
// steps, which stay on screen while the listener switches apps. Keep, Sync
// now, Add older episodes and Remove RSS feed sit below a line. Keep opens a
// sheet of its own over this one, how many of the show's latest episodes stay
// ([_KeepSheet]), and asks before any leave. On Local YouTube,
// which has no RSS feeds, it says what RSS 10 GB adds and costs, and opens
// the plans.
//
// Right after paying for an RSS plan, a welcome sheet offers an RSS feed for
// each YouTube channel or playlist the listener follows ([showRssWelcome]).
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart' show Episode, Feed, SourceKind, User;
import 'cloud.dart' show addOlderEpisodes, failure, feedStatus, podcastApps, startsLate, takeOutOfCloud;
import 'cloud_shows.dart' show feedOf;
import 'features.dart' show listenInOtherApps;
import 'library.dart' show Podcast, PodcastKind;
import 'marks.dart';
import 'plans.dart' show PlansFrom, StorageMeter, catalogPlan, formatBytes, hasCloud, planName, planOffer, planTitle, showPlans, smallestRssPlan;
import 'podcast_apps.dart';
import 'share_sheet.dart' show presentWhiteSheet;
import 'shared_links.dart' show getRssFeed;
import 'sync.dart' show FeedPhase, FeedSync, PlanLimit;
import 'theme.dart' as brand;
import 'ui.dart' show Artwork, Navigation, Services;

/// Opens [show]'s RSS feed sheet: a YouTube playlist or channel the listener
/// follows, or a podcast of their own.
Future<void> showRssSheet(BuildContext context, Podcast show) =>
  presentWhiteSheet(context, _RssSheet(show: show, outer: context));

final class _RssSheet extends StatefulWidget {
  const _RssSheet({required this.show, required this.outer});
  final Podcast show;

  /// The page it opened from, for what goes on once the sheet closes.
  final BuildContext outer;

  @override
  State<_RssSheet> createState() => _RssSheetState();
}

final class _RssSheetState extends State<_RssSheet> {
  late final Services _s = Services.of(context);

  /// Getting its RSS feed, and why that didn't work.
  var _getting = false;
  String? _problem;

  /// Its link just copied, for a moment.
  var _copied = false;
  Timer? _copiedTimer;

  /// The podcast apps this device can open the RSS feed in.
  List<PodcastApp> _apps = const [];

  @override
  void initState() {
    super.initState();
    if (listenInOtherApps) {
      unawaited(podcastApps.then((apps) {
        if (mounted) setState(() => _apps = apps);
      }));
    }
  }

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  /// Closes the sheet, then does [action] on the page it opened from.
  void _after(Future<void> Function(BuildContext outer) action) {
    final outer = widget.outer;
    Navigator.of(context).pop();
    if (outer.mounted) unawaited(action(outer));
  }

  Future<void> _get(Feed? feed) async {
    setState(() {
      _getting = true;
      _problem = null;
    });
    try {
      await getRssFeed(_s.feeds, widget.show, feed);
    } on PlanLimit {
      _after((outer) => showPlans(outer, from: PlansFrom.storageFull, title: 'Your storage is full', cloud: true));
    } catch (e) {
      if (mounted) setState(() => _problem = failure('Couldn’t get its RSS feed', e, other: 'Try again.'));
    } finally {
      if (mounted) setState(() => _getting = false);
    }
  }

  Future<void> _copy(String rss) async {
    await Clipboard.setData(ClipboardData(text: rss));
    if (!mounted) return;
    setState(() => _copied = true);
    _copiedTimer?.cancel();
    _copiedTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_s.feeds, _s.account]),
    builder: (context, _) {
      final user = _s.account.user;
      final feed = feedOf(_s.feeds, widget.show);
      final (content, rows) = switch (feed) {
        Feed(inCloud: true, rssUrl: final rss?) => _ready(feed, rss),
        Feed(inCloud: true) => _uploading(feed),
        _ when hasCloud(user) => (_none(user!, feed), const <Widget>[]),
        _ => (_offer(user), const <Widget>[]),
      };
      return SheetFrame(content: content, rows: rows);
    },
  );

  // Before it has an RSS feed, on an RSS plan.
  List<Widget> _none(User user, Feed? feed) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final show = widget.show;
    final channel = !show.isOwn && show.isChannel;
    final limit = user.storageLimitBytes ?? 0;
    final used = user.storageUsedBytes ?? 0;
    final soft = text.bodyMedium!.copyWith(color: p.fgSoft);
    return [
      _Head(show: show, title: 'Get an RSS feed for ${show.title}', sub: Text('Included in your ${planName(user)}', style: _subStyle(context))),
      const SizedBox(height: 16),
      Text(
        '${channel ? 'Its 10 newest episodes upload' : 'Its videos upload'} from your devices, audio only. '
          'Then Apple Podcasts or any podcast app can follow it, and new episodes arrive on their own.',
        style: soft,
      ),
      const SizedBox(height: 16),
      Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
        Expanded(child: Text('Your storage', style: text.bodyMedium!.copyWith(color: p.fg, fontWeight: FontWeight.w600))),
        Text(
          '${formatBytes(used)} of ${formatBytes(limit)}',
          style: text.bodySmall!.copyWith(color: p.fgSoft, fontFeatures: const [FontFeature.tabularFigures()]),
        ),
      ]),
      const SizedBox(height: 8),
      StorageMeter(used: used, limit: limit, width: double.infinity),
      const SizedBox(height: 18),
      BigButton(label: 'Get RSS feed', glyph: Glyphs.feed, busy: _getting, autofocus: true, onPressed: () => unawaited(_get(feed))),
      if (_problem case final problem?) ...[
        const SizedBox(height: 10),
        Text(problem, style: text.bodySmall!.copyWith(color: p.danger)),
      ],
      if (channel) ...[
        const SizedBox(height: 10),
        Text('You can add older episodes later.', textAlign: TextAlign.center, style: text.bodySmall!.copyWith(color: p.fgSoft)),
      ],
    ];
  }

  // Its first episode uploading: no link yet.
  (List<Widget>, List<Widget>) _uploading(Feed feed) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final sync = _s.feeds.statusOf(feed);
    final (status, failed) = feedStatus(feed, sync);
    final lead = switch (sync) {
      FeedSync(phase: FeedPhase.syncing, :final current?) => current,
      _ => null,
    };
    final fraction = sync?.fraction;
    return (
      [
        _Head(
          show: widget.show,
          title: 'RSS feed of ${widget.show.title}',
          sub: failed
            ? _StatusLine(feed: feed, sync: sync)
            : Row(children: [
                SizedBox.square(dimension: 12, child: CircularProgressIndicator(strokeWidth: 1.5, color: p.link)),
                const SizedBox(width: 8),
                Flexible(child: Text('Uploading the first episode', style: _subStyle(context))),
              ]),
        ),
        const SizedBox(height: 16),
        DecoratedBox(
          decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              if (lead != null)
                Row(children: [
                  SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(value: fraction, strokeWidth: 2, color: p.link, backgroundColor: p.line),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text('“$lead”', maxLines: 2, overflow: TextOverflow.ellipsis, style: text.bodyMedium!.copyWith(color: p.fg)),
                  ),
                  if (fraction != null) ...[
                    const SizedBox(width: 12),
                    Text(
                      '${(fraction * 100).floor()}%',
                      style: text.bodyMedium!.copyWith(
                        color: p.link,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ])
              else
                Text(status, style: text.bodyMedium!.copyWith(color: failed ? p.danger : p.fg)),
              const SizedBox(height: 8),
              Text('Its link shows up here once the first episode is up.', style: text.bodySmall!.copyWith(color: p.fgSoft)),
            ]),
          ),
        ),
      ],
      _manage(feed, older: false),
    );
  }

  // Its link, ready to paste into a podcast app.
  (List<Widget>, List<Widget>) _ready(Feed feed, String rss) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final sync = _s.feeds.statusOf(feed);
    final steps = [
      'In Library, tap ⋯. On a Mac, open the File menu.',
      'Choose Follow a Show by URL.',
      'Paste the link and tap Follow.',
    ];
    return (
      [
        _Head(show: widget.show, title: 'RSS feed of ${widget.show.title}', sub: _StatusLine(feed: feed, sync: sync)),
        const SizedBox(height: 16),
        DecoratedBox(
          decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(12)),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: SelectableText(rss, maxLines: 1, style: text.bodyMedium!.copyWith(color: p.fg, fontSize: 14)),
          ),
        ),
        const SizedBox(height: 10),
        BigButton(
          label: _copied ? 'Copied' : 'Copy RSS feed link',
          glyph: _copied ? Glyphs.check : Glyphs.copy,
          autofocus: true,
          onPressed: () => unawaited(_copy(rss)),
        ),
        if (listenInOtherApps && _apps.isNotEmpty) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final app in _apps)
              TextButton.icon(
                style: p.button(brand.Tone.quiet),
                onPressed: () => openInPodcastApp(app, rss),
                icon: ClipRRect(
                  borderRadius: BorderRadius.circular(5),
                  child: Image.asset(app.icon, width: 18, height: 18, filterQuality: FilterQuality.medium),
                ),
                label: Text(app.web ? '${app.title} (web)' : app.title),
              ),
          ]),
        ],
        const SizedBox(height: 18),
        Text('In Apple Podcasts', style: text.bodyMedium!.copyWith(color: p.fg, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        for (final (i, step) in steps.indexed)
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(width: 20, child: Text('${i + 1}.', style: text.bodyMedium!.copyWith(color: p.fgSoft))),
              Expanded(child: Text(step, style: text.bodyMedium!.copyWith(color: p.fgSoft))),
            ]),
          ),
      ],
      _manage(feed, older: startsLate(feed)),
    );
  }

  /// Below the line: how many episodes it keeps, syncing, older episodes, and
  /// removing it.
  List<Widget> _manage(Feed feed, {required bool older}) => [
    // A podcast of the listener's own has what they put in it.
    if (feed.source?.kind case SourceKind.channel || SourceKind.playlist)
      _Row(
        glyph: Glyphs.layers,
        label: 'Keep',
        value: keepLabel(feed.keep),
        onTap: () => unawaited(presentWhiteSheet(context, _KeepSheet(show: widget.show))),
      ),
    _Row(glyph: Glyphs.sync, label: 'Sync now', onTap: _s.feeds.loading ? null : _s.feeds.syncNow),
    if (older) _Row(glyph: Glyphs.clock, label: 'Add older episodes', onTap: () => _after((outer) => addOlderEpisodes(outer, feed))),
    _Row(glyph: Glyphs.trash, label: 'Remove RSS feed', danger: true, onTap: () => _after((outer) => takeOutOfCloud(outer, feed))),
  ];

  // Local YouTube: what an RSS plan adds, and its price.
  List<Widget> _offer(User? user) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final show = widget.show;
    final plan = smallestRssPlan;
    final current = user == null ? null : catalogPlan(user);
    return [
      _Head(
        show: show,
        title: 'Listen to ${show.title} in any podcast app',
        sub: current == null ? null : Text('You’re on ${planTitle(current)}', style: _subStyle(context)),
      ),
      const SizedBox(height: 16),
      Text(
        'Local YouTube plays it here, in Listenjar. ${planTitle(plan)} also gives it an RSS feed, '
          'for Apple Podcasts, Overcast or Pocket Casts.',
        style: text.bodyMedium!.copyWith(color: p.fgSoft),
      ),
      const SizedBox(height: 16),
      DecoratedBox(
        decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(14)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(planTitle(plan), style: text.bodyLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w700, fontSize: 15)),
            const SizedBox(height: 2),
            Text('${planOffer(plan)} · everything in Local YouTube', style: text.bodySmall!.copyWith(color: p.fgSoft, fontSize: 13)),
          ]),
        ),
      ),
      const SizedBox(height: 16),
      BigButton(
        label: 'See RSS plans',
        glyph: Glyphs.arrow,
        trailingGlyph: true,
        autofocus: true,
        onPressed: () => _after((outer) => showPlans(outer, from: PlansFrom.rssFeed, title: 'Listen to “${show.title}” in any podcast app', cloud: true)),
      ),
    ];
  }
}

/// Right after paying for an RSS plan: what it gives, and an RSS feed for
/// each YouTube channel or playlist the listener follows.
Future<void> showRssWelcome(BuildContext context, User user) =>
  presentWhiteSheet(context, _Welcome(user: user, outer: context));

final class _Welcome extends StatefulWidget {
  const _Welcome({required this.user, required this.outer});
  final User user;
  final BuildContext outer;

  @override
  State<_Welcome> createState() => _WelcomeState();
}

final class _WelcomeState extends State<_Welcome> {
  late final Services _s = Services.of(context);

  /// The YouTube shows followed without an RSS feed as it opened: they stay
  /// listed once they get one.
  late final List<Podcast> _shows = [
    for (final p in _s.library.podcasts)
      if (p.followed && p.kind == PodcastKind.youtubeFeed && !(feedOf(_s.feeds, p)?.inCloud ?? false)) p,
  ];
  final _getting = <int>{};
  final _problems = <int, String>{};

  Future<void> _get(Podcast show) async {
    setState(() {
      _getting.add(show.id);
      _problems.remove(show.id);
    });
    try {
      await getRssFeed(_s.feeds, show, feedOf(_s.feeds, show));
    } on PlanLimit {
      if (mounted) setState(() => _problems[show.id] = 'Your storage is full');
    } catch (e) {
      if (mounted) setState(() => _problems[show.id] = failure('Couldn’t get its RSS feed', e, other: 'Try again.'));
    } finally {
      if (mounted) setState(() => _getting.remove(show.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final plan = catalogPlan(widget.user);
    return ListenableBuilder(
      listenable: _s.feeds,
      builder: (context, _) => SheetFrame(
        content: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Container(
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(14)),
              child: GlyphIcon(Glyphs.feed, size: 22, color: p.link),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            plan == null ? 'Listenjar RSS is on' : 'You’re on ${planTitle(plan)}',
            style: text.titleLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w700, letterSpacing: -0.3),
          ),
          const SizedBox(height: 6),
          Text(
            'Get an RSS feed for any YouTube channel or playlist, for Apple Podcasts or any podcast app.',
            style: text.bodyMedium!.copyWith(color: p.fgSoft),
          ),
          const SizedBox(height: 16),
          if (_shows.isEmpty)
            DecoratedBox(
              decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(14)),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Text(
                  'Find a YouTube channel or playlist. Tap + and pick Follow with RSS feed. '
                    'Once the first episode is up, tap RSS on its page and copy the link.',
                  style: text.bodyMedium!.copyWith(color: p.fgSoft),
                ),
              ),
            )
          else ...[
            Text(
              'YouTube channels and playlists you follow',
              style: text.labelSmall!.copyWith(color: p.fgFaint, fontWeight: FontWeight.w700, letterSpacing: 0.4),
            ),
            const SizedBox(height: 6),
            for (final show in _shows) _show(show),
          ],
          const SizedBox(height: 16),
          BigButton(
            label: _shows.isEmpty ? 'Find a YouTube channel' : 'Find another channel',
            glyph: Glyphs.search,
            quiet: _shows.isNotEmpty,
            onPressed: () {
              final navigation = Navigation.of(widget.outer);
              Navigator.of(context).pop();
              navigation.openSearch(youtube: true);
            },
          ),
          const SizedBox(height: 4),
          TextButton(
            style: p.button(brand.Tone.quiet).copyWith(
              backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
              foregroundColor: WidgetStatePropertyAll(p.fgSoft),
            ),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Done'),
          ),
        ],
        rows: const [],
      ),
    );
  }

  Widget _show(Podcast show) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final feed = feedOf(_s.feeds, show);
    final has = feed?.inCloud ?? false;
    final problem = _problems[show.id];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Artwork(url: show.artworkUrl, title: show.title, size: 40, radius: 10),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(show.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodyMedium!.copyWith(color: p.fg, fontWeight: FontWeight.w600)),
            Text(
              problem ?? (!has ? 'In Listenjar only' : feed!.rssUrl == null ? 'Uploading the first episode' : 'Has an RSS feed'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: text.bodySmall!.copyWith(color: problem != null ? p.danger : p.fgSoft),
            ),
          ]),
        ),
        const SizedBox(width: 8),
        if (has)
          SizedBox.square(dimension: 44, child: Center(child: GlyphIcon(Glyphs.check, size: 20, color: p.link)))
        else
          TextButton(
            style: p.button(brand.Tone.quiet),
            onPressed: _getting.contains(show.id) ? null : () => unawaited(_get(show)),
            child: _getting.contains(show.id)
              ? SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: p.link))
              : const Text('Get RSS feed'),
          ),
      ]),
    );
  }
}

/// How many of a show's latest episodes its RSS feed can keep; null for all the
/// storage has room for.
const _keeps = <int?>[5, 10, 25, 50, null];

/// What keeping the [latest] episodes is called; null for all that fit.
String keepLabel(int? latest) => latest == null ? 'All that fit' : 'Latest $latest';

/// The uploaded episodes of [episodes], a feed's, that leave the listener's
/// storage once it keeps only the [latest]: those with as many newer ones
/// uploaded, as the backend has it (let_go_of_older.sql).
List<Episode> _leaving(List<Episode> episodes, int latest) {
  final held = [
    for (final e in episodes)
      if (e.waiting != true && e.uploadedAt != null) (at: DateTime.parse(e.publishedAt), episode: e),
  ]..sort((a, b) => b.at.compareTo(a.at));
  return [for (final h in held.skip(latest)) h.episode];
}

/// How many episodes the RSS feed of [show] keeps, over its RSS feed sheet:
/// picking a number closes it, once the listener is sure if any leave now.
final class _KeepSheet extends StatefulWidget {
  const _KeepSheet({required this.show});
  final Podcast show;

  @override
  State<_KeepSheet> createState() => _KeepSheetState();
}

final class _KeepSheetState extends State<_KeepSheet> {
  late final Services _s = Services.of(context);

  /// The choice being made, in a record as null is one too.
  ({int? latest})? _picking;
  String? _problem;

  Future<void> _pick(Feed feed, int? latest) async {
    if (latest == feed.keep) return Navigator.of(context).pop();
    void picking() => setState(() {
      _picking = (latest: latest);
      _problem = null;
    });
    picking();
    try {
      if (latest != null) {
        // Asked for now: the feed's own count is from when the list was last
        // refreshed, before what was uploaded since.
        final leaving = _leaving(await _s.feeds.episodes(feed), latest);
        if (!mounted) return;
        if (leaving.isNotEmpty) {
          // Nothing goes on while it asks.
          setState(() => _picking = null);
          if (!await _sure(feed, latest, leaving) || !mounted) return;
          picking();
        }
      }
      await _s.feeds.keepLatest(feed, latest);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) setState(() => _problem = failure('Couldn’t change how many it keeps', e, other: 'Try again.'));
    } finally {
      if (mounted) setState(() => _picking = null);
    }
  }

  /// Asks before [leaving] go from the listener's storage.
  Future<bool> _sure(Feed feed, int latest, List<Episode> leaving) async {
    final one = leaving.length == 1;
    final bytes = formatBytes(leaving.fold(0, (sum, e) => sum + (e.byteLength ?? 0)));
    // A video another of their shows has stays for it.
    final frees = _s.feeds.cloud.length > 1 ? 'up to $bytes' : bytes;
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) {
        final p = brand.Surface.of(context);
        final text = Theme.of(context).textTheme;
        return Dialog(
          backgroundColor: p.sheet,
          surfaceTintColor: p.sheet,
          insetPadding: const EdgeInsets.all(24),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
                Text('Keep the latest $latest?', style: _titleStyle(context)),
                const SizedBox(height: 8),
                Text(
                  '${one ? '1 older episode leaves' : '${leaving.length} older episodes leave'} your storage now, which frees $frees. '
                    '${one ? 'It still plays' : 'They still play'} here, from YouTube. The RSS feed link stays the same.',
                  style: text.bodyMedium!.copyWith(color: p.fgSoft),
                ),
                const SizedBox(height: 20),
                BigButton(label: 'Keep latest $latest', autofocus: true, onPressed: () => Navigator.pop(context, true)),
                const SizedBox(height: 8),
                BigButton(label: 'Cancel', quiet: true, onPressed: () => Navigator.pop(context, false)),
              ]),
            ),
          ),
        );
      },
    );
    return sure ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ListenableBuilder(
      listenable: _s.feeds,
      builder: (context, _) {
        final text = Theme.of(context).textTheme;
        final feed = feedOf(_s.feeds, widget.show);
        return SheetFrame(
          content: [
            Row(children: [
              Expanded(child: Text('Episodes to keep', style: _titleStyle(context))),
              if (MediaQuery.sizeOf(context).width >= 760) const _Close(),
            ]),
            const SizedBox(height: 4),
            Text('When a new one arrives, the oldest leaves your storage.', style: text.bodyMedium!.copyWith(color: p.fgSoft)),
            const SizedBox(height: 16),
            Material(
              color: p.well,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: Column(children: [
                for (final (i, latest) in _keeps.indexed) ...[
                  if (i > 0) Divider(height: 1, thickness: 1, color: p.line),
                  _choice(feed, latest),
                ],
              ]),
            ),
            if (_problem case final problem?) ...[
              const SizedBox(height: 10),
              Text(problem, style: text.bodySmall!.copyWith(color: p.danger)),
            ],
          ],
          rows: const [],
        );
      },
    );
  }

  Widget _choice(Feed? feed, int? latest) {
    final p = brand.Surface.of(context);
    final chosen = feed != null && feed.keep == latest;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: chosen,
      child: TextButton(
        onPressed: feed == null || _picking != null ? null : () => unawaited(_pick(feed, latest)),
        style: TextButton.styleFrom(
          minimumSize: const Size(double.infinity, 48),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          alignment: Alignment.centerLeft,
          foregroundColor: p.fg,
          disabledForegroundColor: p.fg,
          shape: const RoundedRectangleBorder(),
          textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        child: Row(children: [
          Expanded(child: Text(keepLabel(latest))),
          if (_picking case (latest: final picking) when picking == latest)
            SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: p.link))
          else if (chosen)
            GlyphIcon(Glyphs.check, size: 20, color: p.link),
        ]),
      ),
    );
  }
}

TextStyle _titleStyle(BuildContext context) => Theme.of(context).textTheme.titleMedium!.copyWith(
  color: brand.Surface.of(context).fg,
  fontSize: 17,
  fontWeight: FontWeight.w700,
  height: 1.25,
  letterSpacing: -0.2,
);

TextStyle _subStyle(BuildContext context) =>
  Theme.of(context).textTheme.bodySmall!.copyWith(color: brand.Surface.of(context).fgSoft, fontSize: 13);

/// The sheet's frame: [content] at a 24px inset, then [rows] below a line.
final class SheetFrame extends StatelessWidget {
  const SheetFrame({super.key, required this.content, required this.rows});
  final List<Widget> content;
  final List<Widget> rows;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(top: 4, bottom: rows.isEmpty ? 22 : 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: content),
          ),
          if (rows.isNotEmpty) ...[
            const SizedBox(height: 18),
            Divider(height: 1, indent: 24, endIndent: 24, color: p.line),
            const SizedBox(height: 8),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: rows),
            ),
          ],
        ]),
      ),
    );
  }
}

/// The show's artwork, the sheet's title and a line under it; a close
/// button on a wide window, where the sheet is a dialog.
final class _Head extends StatelessWidget {
  const _Head({required this.show, required this.title, this.sub});
  final Podcast show;
  final String title;
  final Widget? sub;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    return Row(children: [
      Artwork(url: show.artworkUrl, title: show.title, size: 48, radius: 12),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _titleStyle(context),
          ),
          if (sub case final sub?) ...[const SizedBox(height: 3), sub],
        ]),
      ),
      if (wide) const _Close(),
    ]);
  }
}

/// Closes the sheet on a wide window, where it's a dialog.
final class _Close extends StatelessWidget {
  const _Close();

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Transform.translate(
      offset: const Offset(10, 0),
      child: IconButton(
        tooltip: 'Close',
        constraints: const BoxConstraints.tightFor(width: 44, height: 44),
        onPressed: () => Navigator.of(context).pop(),
        icon: GlyphIcon(Glyphs.close, size: 18, color: p.fgSoft),
      ),
    );
  }
}

/// What the RSS feed's sync is doing, beside a dot.
final class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.feed, required this.sync});
  final Feed feed;
  final FeedSync? sync;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final (status, failed) = feedStatus(feed, sync, size: true);
    return Row(children: [
      Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: switch (sync?.phase) {
            FeedPhase.failed when failed => p.danger,
            FeedPhase.upToDate => p.ok,
            FeedPhase.syncing || FeedPhase.scanning => p.link,
            _ => p.fgFaint,
          },
        ),
      ),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          status,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: _subStyle(context).copyWith(color: failed ? p.danger : p.fgSoft),
        ),
      ),
    ]);
  }
}

/// The sheet's one main action, full width: accent, or [quiet].
final class BigButton extends StatelessWidget {
  const BigButton({
    super.key,
    required this.label,
    this.glyph,
    required this.onPressed,
    this.busy = false,
    this.quiet = false,
    this.trailingGlyph = false,
    this.autofocus = false,
  });
  final String label;
  final Glyph? glyph;
  final VoidCallback? onPressed;
  final bool busy;
  final bool quiet;

  /// The glyph after the label, as an arrow onward.
  final bool trailingGlyph;

  /// Focused as the sheet opens, so Return presses it, as Share's does.
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final color = quiet ? p.fg : brand.white;
    final icon = busy
      ? SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2, color: color))
      : switch (glyph) {
          final glyph? => GlyphIcon(glyph, size: 18, color: color),
          null => null,
        };
    final style = p.button(quiet ? brand.Tone.quiet : brand.Tone.accent).copyWith(
      minimumSize: const WidgetStatePropertyAll(Size(double.infinity, 50)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    );
    return brand.accentShadow(
      enabled: !quiet && onPressed != null,
      child: FilledButton(
        autofocus: autofocus,
        style: style,
        onPressed: busy ? null : onPressed,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          if (icon != null && !trailingGlyph) ...[icon, const SizedBox(width: 8)],
          Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (icon != null && trailingGlyph) ...[const SizedBox(width: 8), icon],
        ]),
      ),
    );
  }
}

/// A row below the line: a glyph and what it does, 48pt tall, with the
/// [value] it's set to at its end, where it changes one.
final class _Row extends StatelessWidget {
  const _Row({required this.glyph, required this.label, this.value, required this.onTap, this.danger = false});
  final Glyph glyph;
  final String label;
  final String? value;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final color = onTap == null ? p.fgFaint : danger ? p.danger : p.fg;
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        minimumSize: const Size(double.infinity, 48),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        alignment: Alignment.centerLeft,
        foregroundColor: color,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: Theme.of(context).textTheme.bodyMedium!.copyWith(fontSize: 15, fontWeight: FontWeight.w500),
      ),
      child: Row(children: [
        GlyphIcon(glyph, size: 18, color: danger ? p.danger : onTap == null ? p.fgFaint : p.fgSoft),
        const SizedBox(width: 12),
        Expanded(child: Text(label)),
        if (value case final value?)
          DecoratedBox(
            decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(
                  value,
                  style: TextStyle(color: p.onTint, fontSize: 13.5, fontFeatures: const [FontFeature.tabularFigures()]),
                ),
                const SizedBox(width: 4),
                GlyphIcon(Glyphs.unfold, size: 16, color: p.onTint),
              ]),
            ),
          ),
      ]),
    );
  }
}
