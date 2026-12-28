// Local YouTube's free week, just started (plans.dart): a white sheet that
// says it's on, until which day, and that there's nothing to pay, as apps with
// a free trial do (DESIGN.md "Free week"). Then one way on: to a first YouTube
// channel, or back to the one the listener was following when they needed a
// plan.
import 'package:material_ui/material_ui.dart';

import 'marks.dart';
import 'plans.dart' show localYearly;
import 'rss_sheet.dart' show BigButton, SheetFrame;
import 'share_sheet.dart' show presentWhiteSheet;
import 'theme.dart' as brand;
import 'ui.dart' show Navigation, spokenDay;

/// Says the free week is on, until [ends]. [next] is what the listener was
/// doing, "Follow “Lex Fridman”", which its button goes back to; with none, it
/// finds a YouTube channel. Whether they pressed [next].
Future<bool> showFreeWeek(BuildContext context, DateTime ends, {String? next}) async {
  var goOn = false;
  await presentWhiteSheet(context, _FreeWeek(ends: ends, next: next, onNext: () => goOn = true, outer: context));
  return goOn;
}

final class _FreeWeek extends StatelessWidget {
  const _FreeWeek({required this.ends, required this.next, required this.onNext, required this.outer});
  final DateTime ends;
  final String? next;
  final VoidCallback onNext;
  final BuildContext outer;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    Widget line(Glyph glyph, String what, String why) => Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(padding: const EdgeInsets.only(top: 1), child: GlyphIcon(glyph, size: 20, color: p.link)),
      const SizedBox(width: 12),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(what, style: text.bodyMedium!.copyWith(color: p.fg, fontWeight: FontWeight.w600)),
          const SizedBox(height: 2),
          Text(why, style: text.bodySmall!.copyWith(color: p.fgSoft)),
        ]),
      ),
    ]);
    return SheetFrame(
      content: [
        // The dialog's top is close, for sheets headed by a row.
        if (MediaQuery.sizeOf(context).width >= 760) const SizedBox(height: 8),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Container(
            width: 44,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(color: p.tint, borderRadius: BorderRadius.circular(14)),
            child: GlyphIcon(Glyphs.check, size: 22, color: p.link),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Your free week is on',
          style: text.titleLarge!.copyWith(color: p.fg, fontWeight: FontWeight.w700, letterSpacing: -0.3),
        ),
        const SizedBox(height: 6),
        Text(
          'Local YouTube is yours until ${spokenDay(ends)}. There’s nothing to pay now.',
          style: text.bodyMedium!.copyWith(color: p.fgSoft),
        ),
        const SizedBox(height: 16),
        DecoratedBox(
          decoration: BoxDecoration(color: p.well, borderRadius: BorderRadius.circular(14)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              line(Glyphs.plus, 'Today', 'Follow a YouTube channel. Its new videos show up here as episodes.'),
              const SizedBox(height: 14),
              line(Glyphs.clock, spokenDay(ends), 'Your free week ends by itself. Keep Local YouTube for $localYearly if you like it.'),
            ]),
          ),
        ),
        const SizedBox(height: 18),
        BigButton(
          label: next ?? 'Find a YouTube channel',
          glyph: next == null ? Glyphs.search : Glyphs.plus,
          autofocus: true,
          onPressed: () {
            final navigation = Navigation.of(outer);
            Navigator.of(context).pop();
            next == null ? navigation.openSearch(youtube: true) : onNext();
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
    );
  }
}
