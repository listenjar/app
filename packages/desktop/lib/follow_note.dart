// The note once the listener follows one show by hand, wherever they do:
// search, a link, the show's own page, YouTube. Where the show can bring new
// episodes and doesn't tell of them yet, it offers that, with the switch the
// show's own menu has (setNotify in notifications_page.dart), and then says
// it will. It goes by itself, asks nothing else, and never comes for shows
// that arrive many at once, from an import or another device.
//
// With the offer it's a card over the page, above the mini player and the
// tabs ([notesOver] says where); every other note is the bar tell (ui.dart)
// makes.
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show clampDouble;

import 'package:material_ui/material_ui.dart';

import 'library.dart' show Podcast;
import 'marks.dart';
import 'notifications.dart' show canNotify;
import 'notifications_page.dart' show NotifyFrom, setNotify;
import 'theme.dart' as brand;
import 'ui.dart';

/// Says that [show] is followed now, and offers to notify of its new episodes
/// if it can and doesn't. It takes the place of the note there now, or with
/// [after] comes once that one has had its time.
void tellFollowed(BuildContext context, Podcast show, {bool after = false}) {
  final Services(:library, :podcasts) = Services.of(context);
  final now = library.podcast(show.id);
  if (now == null || !now.followed) return;
  if (!canNotify || now.notify || !podcasts.bringsNew(now)) return tell(context, 'Following “${now.title}”.', after: after);
  // The page it was followed from may be gone by the time they take it up.
  final root = Navigator.of(context, rootNavigator: true).context;
  var taken = false;
  _show(root, after: after, (
    before: 'Following “',
    title: now.title,
    after: '”.',
    notify: () {
      if (taken) return;
      taken = true;
      unawaited(_notify(root, show.id));
    },
  ));
}

Future<void> _notify(BuildContext root, int id) async {
  ScaffoldMessenger.maybeOf(root)?.hideCurrentSnackBar(reason: SnackBarClosedReason.action);
  final show = Services.of(root).library.podcast(id);
  // Unfollowed since.
  if (show == null || !show.followed) return;
  if (!await setNotify(root, show, true, from: NotifyFrom.follow) || !root.mounted) return;
  // Its end stays in one piece, so that no line has a word alone.
  _show(root, (before: 'We’ll tell you when “', title: show.title, after: '” has\u00A0a\u00A0new\u00A0episode.', notify: null));
}

typedef _Said = ({String before, String title, String after, VoidCallback? notify});

void _show(BuildContext root, _Said said, {bool after = false}) {
  final messenger = ScaffoldMessenger.maybeOf(root);
  if (!after) messenger?.hideCurrentSnackBar();
  messenger?.showSnackBar(SnackBar(
    behavior: SnackBarBehavior.floating,
    backgroundColor: brand.inkFloat,
    elevation: 0,
    padding: EdgeInsets.zero,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(16)),
      side: BorderSide(color: brand.inkLine),
    ),
    duration: said.notify != null ? const Duration(seconds: 8) : const Duration(seconds: 4),
    // A screen reader takes longer than that to get to the button.
    persist: said.notify != null && MediaQuery.accessibleNavigationOf(root),
    content: _Note(said),
  ));
}

/// Where the note goes over the Scaffold in [child]: in the middle of the
/// page, which starts at [left] and ends [right] short of the window, and
/// clear of what floats over its bottom, [above] tall. No wider than a line of
/// it reads well.
Widget notesOver(BuildContext context, {double left = 0, double right = 0, double above = 0, required Widget child}) {
  final theme = Theme.of(context).snackBarTheme;
  final window = MediaQuery.sizeOf(context).width;
  final side = math.max(12.0, (window - left - right - 480) / 2);
  final width = math.max(1.0, window - left - right - 2 * side);
  return SnackBarTheme(
    data: theme.copyWith(
      insetPadding: EdgeInsets.fromLTRB(left + side, 0, right + side, above + 10),
      // Only the note floats, but a bar's width counts as if it did when it
      // chooses whether its action goes under its words: a quarter of the
      // window less Material's own margins, as ever.
      actionOverflowThreshold: clampDouble(0.25 * (window - 30) / width, 0, 1),
    ),
    child: child,
  );
}

final class _Note extends StatelessWidget {
  const _Note(this.said);
  final _Said said;

  @override
  Widget build(BuildContext context) => MediaQuery.withClampedTextScaling(
    maxScaleFactor: 2,
    child: Builder(builder: (context) {
      final style = Theme.of(context).textTheme.bodyMedium!.copyWith(color: brand.snow, fontSize: 15, height: 1.35);
      final scaler = MediaQuery.textScalerOf(context);
      // Large text needs every place to break a line, and leaves the words no
      // room beside the button.
      final large = scaler.scale(15) > 20;
      final words = Text.rich(
        TextSpan(children: [
          TextSpan(text: said.before),
          TextSpan(text: said.title, style: const TextStyle(fontWeight: FontWeight.w600)),
          TextSpan(text: large ? said.after.replaceAll('\u00A0', ' ') : said.after),
        ]),
        style: style,
      );
      final notify = said.notify;
      if (notify == null) {
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 60),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            child: Align(alignment: Alignment.centerLeft, heightFactor: 1, child: words),
          ),
        );
      }
      final button = TextButton.icon(
        style: brand.Palette.ink.button(brand.Tone.accent).copyWith(
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14, vertical: 6)),
        ),
        onPressed: notify,
        icon: GlyphIcon(Glyphs.bell, size: scaler.scale(18)),
        label: const Text('Notify me'),
      );
      return large
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
            Padding(padding: const EdgeInsets.fromLTRB(18, 14, 18, 10), child: words),
            Padding(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), child: button),
          ])
        : Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 8, 8),
            child: Row(children: [
              Expanded(child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: words)),
              const SizedBox(width: 12),
              button,
            ]),
          );
    }),
  );
}
