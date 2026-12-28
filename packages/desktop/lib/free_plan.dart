// What the Free plan may do with YouTube, asked where the listener presses.
// An episode of a playlist, a channel or a podcast of their own plays, one
// at a time, and starting one says so first; queueing, following and
// downloading from YouTube take a plan. Single videos play and queue as any
// episode; podcasts do everything. The rules are podcasts.dart's
// (playsAlone, mayDownload); here are their questions.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'library.dart' show PodcastEpisode;
import 'marks.dart';
import 'plans.dart' show PlansFrom, showPlans;
import 'theme.dart' as brand;
import 'ui.dart';

/// Plays [episode] as the listener pressed it, on a show's page listed
/// [oldestFirst] or not. One that plays alone asks first each time it's
/// started; the one loaded already just plays on. Whether it plays.
Future<bool> startEpisode(BuildContext context, PodcastEpisode episode, {bool? oldestFirst}) async {
  final s = Services.of(context);
  if (!s.player.holds(episode) && s.podcasts.playsAlone(episode)) {
    if (!await _playOne(context)) return false;
  }
  unawaited(s.player.playEpisode(episode, oldestFirst: oldestFirst));
  return true;
}

/// Puts [episodes] in Up Next, at its end or [first]. Those that play alone
/// stay out; when that's all of them, offers the plans.
Future<void> queueEpisodes(BuildContext context, List<PodcastEpisode> episodes, {bool first = false}) async {
  final s = Services.of(context);
  final playable = [for (final e in episodes) if (e.live == null) e];
  final may = [for (final e in playable) if (!s.podcasts.playsAlone(e)) e.id];
  if (may.isEmpty && playable.isNotEmpty) {
    await showPlans(context, from: PlansFrom.queue, title: 'Queue up every episode');
    return;
  }
  if (first) {
    may.reversed.forEach(s.library.playNext);
  } else {
    s.library.playLast(may);
  }
}

/// Downloads [episode], with its picture or without as [video] says, or else
/// as the listener has it in Settings; or offers the plans.
Future<void> downloadEpisode(BuildContext context, PodcastEpisode episode, {bool? video}) async {
  final s = Services.of(context);
  final picture = video ?? s.downloads.withVideo(episode);
  if (!s.podcasts.mayDownload(episode, video: picture)) {
    await showPlans(context, from: PlansFrom.download, title: picture ? 'Watch YouTube offline' : 'Listen to YouTube offline');
    return;
  }
  await s.downloads.download(episode, video: video);
}

const _planAdds = [
  'Every episode, one after another',
  'Following, with new videos in sync',
  'YouTube downloads, to listen offline',
];

/// Says that the episode plays alone and what a plan adds. True to play it.
Future<bool> _playOne(BuildContext context) async {
  final play = await showDialog<bool>(
    context: context,
    builder: (context) {
      final p = brand.Surface.of(context);
      final text = Theme.of(context).textTheme;
      return AlertDialog(
        backgroundColor: p.sheet,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
        title: Text('Play this one episode?', style: text.titleLarge),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text(
              'Free plays one episode at a time from a channel or playlist. A plan adds:',
              style: text.bodyMedium!.copyWith(color: p.fgSoft),
            ),
            const SizedBox(height: 14),
            for (final perk in _planAdds)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(top: 1), child: GlyphIcon(Glyphs.check, size: 17, color: p.link)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(perk, style: text.bodySmall!.copyWith(color: p.fg))),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton(
            style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Play this episode'),
          ),
          TextButton(
            style: p.button(brand.Tone.accent, brand.ButtonSize.sm),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('See plans'),
          ),
        ],
      );
    },
  );
  if (play == false && context.mounted) unawaited(showPlans(context, from: PlansFrom.playOne, title: 'Every episode, with a plan'));
  return play ?? false;
}
