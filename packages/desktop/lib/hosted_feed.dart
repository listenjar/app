// A show's Listenjar RSS feed, on the show's own page (show_page.dart):
// what its sync is doing, and how far the video uploading now has got. A
// show in the listener's Cloud is the show it was: its episodes list and
// play as before, Listenjar's copies first (stored_audio.dart).
import 'package:material_ui/material_ui.dart';

import 'backend/api.dart';
import 'cloud.dart' show feedStatus;
import 'sync.dart';
import 'theme.dart' as brand;
import 'ui.dart' show EveryMinute, Services, YouTubeSignInCard, getTheApp;
import 'youtube.dart' show wantsApp, wantsYouTube;

/// What the feed's sync is doing, in a line with a dot, and how far the
/// episode uploading now has got.
final class FeedSyncLine extends StatelessWidget {
  const FeedSyncLine({super.key, required this.feed});
  final Feed feed;

  @override
  Widget build(BuildContext context) => EveryMinute(builder: _line);

  Widget _line(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final p = brand.Surface.of(context);
    final sync = Services.of(context).feeds.statusOf(feed);
    final (status, failed) = feedStatus(feed, sync);
    final phase = sync?.phase ?? FeedPhase.waiting;
    // The RSS feed syncs by itself once they're in (main.dart).
    if (phase == FeedPhase.failed && wantsYouTube(sync?.error)) return YouTubeSignInCard(error: sync?.error);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 7,
          height: 7,
          // Beside the first line of two.
          margin: EdgeInsets.only(top: (MediaQuery.textScalerOf(context).scale(text.bodySmall!.fontSize!) * (text.bodySmall!.height ?? 1.2) - 7) / 2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: switch (phase) {
              FeedPhase.failed when !failed => p.fgFaint,
              FeedPhase.failed => p.danger,
              FeedPhase.upToDate => p.ok,
              FeedPhase.syncing || FeedPhase.scanning => p.link,
              FeedPhase.waiting => p.fgFaint,
            },
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            status,
            style: text.bodySmall!.copyWith(color: failed ? p.danger : p.fgSoft),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ]),
      if (phase == FeedPhase.failed && failed && sync?.error is! PlanLimit && wantsApp(sync?.error, youtube: true)) ...[
        const SizedBox(height: 10),
        Padding(padding: const EdgeInsets.only(left: 15), child: getTheApp(context)),
      ],
      if (phase == FeedPhase.syncing && sync?.fraction != null) ...[
        const SizedBox(height: 8),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(value: sync!.fraction, minHeight: 3, color: p.link, backgroundColor: p.track),
          ),
        ),
      ],
    ]);
  }
}
