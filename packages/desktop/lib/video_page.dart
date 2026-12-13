// A YouTube video, a show of its own single episode, on its sleeve: the
// channel it's from, play, keep or add to a podcast, download, and its
// description. Nothing of it syncs: YouTube is asked about it each time its
// page opens, and the library keeps what it says. One that's live, or still
// to come, opens on YouTube until it has ended; one that doesn't play says
// why, in YouTube's words.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'marks.dart';
import 'menu.dart';
import 'shared_links.dart' show addVideoToOwnPodcast, openChannelOfShow;
import 'share_sheet.dart' show showShareSheet;
import 'shell.dart' show wideWidth;
import 'show_page.dart' show removeShow;
import 'sleeve.dart';
import 'theme.dart' as brand;
import 'ui.dart';
import 'youtube.dart' show LiveState, VideoPage;
import 'youtube_results.dart' show addVideoMenu;

final _log = Logger('video');

final class VideoSleeve extends StatefulWidget {
  const VideoSleeve({super.key, required this.show, this.said, this.startAt});
  final Podcast show;

  /// What YouTube has just said of it, if it was asked.
  final VideoPage? said;

  /// Optional start timestamp (`?t=`) from a shared link.
  final Duration? startAt;

  @override
  State<VideoSleeve> createState() => _VideoSleeveState();
}

final class _VideoSleeveState extends State<VideoSleeve> {
  final _life = CancellationToken();
  late VideoPage? _said = widget.said;
  bool _asking = false;
  bool _jumped = false;

  @override
  void initState() {
    super.initState();
    if (_said == null) unawaited(_ask());
    if (widget.startAt case final at? when at > Duration.zero) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _jumped) return;
        _jumped = true;
        final s = Services.of(context);
        final e = s.library.episodes(widget.show.id).firstOrNull;
        if (e != null && e.live == null) {
          unawaited(s.player.playEpisode(e, startAt: at));
        }
      });
    }
  }

  Future<void> _ask() async {
    _asking = true;
    // Not while the page is being built.
    await Future<void>.delayed(Duration.zero);
    if (!mounted) return;
    try {
      final id = widget.show.source!.id;
      _said = await Services.of(context).podcasts.videoPage(id, _life.merge(TimeoutCancellationToken(const Duration(seconds: 30))));
    } catch (e) {
      // What's here of it will do.
      _log.info('Couldn’t ask for video ${widget.show.id}', e);
    }
    _asking = false;
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _life.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Services.of(context);
    final show = widget.show;
    final e = s.library.episodes(show.id).firstOrNull;
    final link = show.source!;
    final text = Theme.of(context).textTheme;
    if (e == null) return const SizedBox.shrink();
    final notes = s.library.description(e.id);
    // What's downloaded plays, whatever YouTube says by now.
    final unavailable = e.downloaded || e.live != null ? null : _said?.unavailable;
    final plays = unavailable == null && e.live == null;
    return SleevePage(
      artwork: show.artworkUrl ?? e.artwork,
      title: show.title,
      info: videoInfo(
        context,
        channel: SleeveLink(label: show.author, onPressed: () => unawaited(openChannelOfShow(context, show))),
        title: show.title,
        live: e.live == LiveState.live,
        meta: episodeMeta(e, withLength: unavailable == null),
        actions: [
          if (plays) PlayPill(episode: e) else OpenOnYouTube(url: link.url, tone: brand.Tone.accent, pill: true),
          Dropdown(
            tone: MenuTone.ink,
            items: addVideoMenu(
              context,
              kept: show.followed,
              keep: () {
                s.library.follow(show.id);
                tell(context, 'Added “${show.title}” to your library.');
              },
              remove: () => unawaited(removeShow(context, show)),
              add: (own) => unawaited(addVideoToOwnPodcast(context, link.url, own, title: e.live == null ? e.title : null, duration: e.duration)),
            ),
            builder: (context, menu) => SleeveCircle(
              icon: show.followed ? Glyphs.check : Glyphs.plus,
              tooltip: show.followed ? 'In Library' : 'Add to Library or a podcast',
              onPressed: menu.toggle,
            ),
          ),
          if (plays) DownloadButton(episode: e),
        ],
        under: [
          if (s.podcasts.offline) ...[const SizedBox(height: 16), const OfflineLine()],
          if (unavailable != null) ...[const SizedBox(height: 16), problem(context, 'YouTube says: $unavailable')],
        ],
      ),
      actions: [
        Builder(
          builder: (context) => GlassIcon(
            icon: Glyphs.share,
            tooltip: 'Share',
            size: 21,
            onPressed: () => unawaited(showShareSheet(context, e, at: episodePosition(s, e))),
          ),
        ),
        ...switch (episodeActions(
          context,
          e,
          includeShare: false,
          danger: [
            if (show.followed)
              MenuEntry('Remove from Library', icon: Glyphs.minusCircle, danger: true, onPressed: () => unawaited(removeShow(context, show))),
          ],
        )) {
          final items when items.isNotEmpty => [glassMore(items)],
          _ => const <Widget>[],
        },
      ],
      children: [
        if (kIsWeb) const WebAppInstallNudge(),
        if (notes.isNotEmpty)
          ConstrainedBox(constraints: const BoxConstraints(maxWidth: 680), child: ShowNotes(html: notes, episode: plays ? e : null, onInk: true))
        else if (_asking)
          const NotesSkeleton()
        else if (_said != null)
          Text('No description.', style: text.bodyMedium!.copyWith(color: brand.snowSoft)),
      ],
    );
  }
}

/// A video's page while YouTube is asked what it is, or where it said that
/// it won't tell: why ([error]), with [retry] when asking again may help.
final class VideoOpening extends StatelessWidget {
  const VideoOpening({super.key, required this.link, this.unavailable, this.error});
  final YouTubeLink link;

  /// Why YouTube won't say, in its words.
  final String? unavailable;

  /// The row that says asking failed.
  final Widget? error;

  @override
  Widget build(BuildContext context) => SleevePage(
    artwork: videoThumbnail(link.id),
    title: kindLabel(link.kind),
    info: videoInfo(
      context,
      channel: null,
      title: kindLabel(link.kind),
      meta: '',
      actions: [
        if (unavailable != null || error != null)
          OpenOnYouTube(url: link.url, tone: brand.Tone.quietOnInk, pill: true),
      ],
      under: [
        if (unavailable case final reason?) ...[const SizedBox(height: 16), problem(context, 'YouTube says: $reason')],
      ],
    ),
    children: [
      if (error case final error?) error
      else if (unavailable == null) const NotesSkeleton(),
    ],
  );
}

/// What sits beside a video's artwork: a LIVE tag where [meta] would be,
/// while it's [live].
Widget videoInfo(
  BuildContext context, {
  required Widget? channel,
  required String title,
  required String meta,
  bool live = false,
  required List<Widget> actions,
  required List<Widget> under,
}) {
  final text = Theme.of(context).textTheme;
  final wide = MediaQuery.sizeOf(context).width >= wideWidth;
  return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    ?channel,
    Text(title, style: text.headlineMedium!.copyWith(color: brand.snow, fontSize: wide ? 34 : 26, height: 1.12)),
    if (live) ...[
      const SizedBox(height: 12),
      const LiveTag(live: LiveState.live),
    ] else if (meta.isNotEmpty) ...[
      const SizedBox(height: 10),
      Text(meta, style: text.bodyMedium!.copyWith(color: brand.snowSoft, fontSize: 14, fontFeatures: const [FontFeature.tabularFigures()])),
    ],
    if (actions.isNotEmpty) ...[
      const SizedBox(height: 20),
      Wrap(spacing: 10, runSpacing: 10, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
    ],
    ...under,
  ]);
}

/// A description on its way.
final class NotesSkeleton extends StatelessWidget {
  const NotesSkeleton({super.key});

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 680),
    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final width in const [1.0, 0.94, 0.97, 0.6])
        FractionallySizedBox(
          widthFactor: width,
          child: Container(
            height: 12,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(color: brand.inkLine, borderRadius: BorderRadius.circular(4)),
          ),
        ),
    ]),
  );
}
