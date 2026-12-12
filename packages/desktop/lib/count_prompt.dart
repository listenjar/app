// Asks to count the app's use, once, over the window, only where the law wants
// it asked (analytics.dart). Either answer is one press, and the same size;
// left without one, by Android's back, nothing is counted and the next start
// asks again.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'marks.dart';
import 'theme.dart' as brand;
import 'ui.dart';

/// What's counted, on the website.
Future<void> openWhatIsCounted() =>
  launchUrl(currentConfig().web.resolve('/privacy#use'), mode: LaunchMode.externalApplication);

final class CountPrompt extends StatefulWidget {
  const CountPrompt({super.key, required this.child});
  final Widget child;

  @override
  State<CountPrompt> createState() => _CountPromptState();
}

final class _CountPromptState extends State<CountPrompt> {
  late final _analytics = Services.of(context).analytics;
  var _asked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _analytics
      ..removeListener(_changed)
      ..addListener(_changed);
    WidgetsBinding.instance.addPostFrameCallback((_) => _changed());
  }

  @override
  void dispose() {
    _analytics.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (_asked || !mounted || !_analytics.asking) return;
    _asked = true;
    unawaited(_ask());
  }

  Future<void> _ask() async {
    final yes = await showDialog<bool>(context: context, barrierDismissible: false, builder: (_) => const _Question());
    if (yes == null) return;
    final kept = await _analytics.choose(yes);
    if (!kept && mounted) tell(context, 'Couldn’t save your answer. Settings → Privacy has it too.');
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

final class _Question extends StatelessWidget {
  const _Question();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget point(Glyph icon, String what) => Row(children: [
      GlyphIcon(icon, size: 20, color: brand.accent),
      const SizedBox(width: 12),
      Expanded(child: Text(what, style: text.bodyMedium!.copyWith(fontSize: 14.5, height: 1.3))),
    ]);
    Widget answer(String label, brand.Tone tone, bool yes) => TextButton(
      style: brand.button(tone),
      onPressed: () => Navigator.pop(context, yes),
      child: Text(label),
    );
    return Dialog(
      backgroundColor: brand.white,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusCard)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400),
        // A short window scrolls what it says and keeps its answers.
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(28, 24, 28, 0),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), boxShadow: const [brand.shadowAccent]),
                    child: logoTile(size: 52),
                  ),
                ),
                const SizedBox(height: 16),
                Semantics(
                  header: true,
                  child: Text('Help make Listenjar better', textAlign: TextAlign.center, style: text.titleLarge!.copyWith(fontSize: 24)),
                ),
                const SizedBox(height: 6),
                Text(
                  'Share how the app gets used, so we know what to fix and build next.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium!.copyWith(color: brand.fgSoft),
                ),
                const SizedBox(height: 20),
                point(Glyphs.playing, 'Counts opening the app, playing and errors'),
                const SizedBox(height: 10),
                point(Glyphs.lock, 'Never your shows, searches or links'),
                const SizedBox(height: 10),
                point(Glyphs.gear, 'Turn it off any time in Settings'),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 20, 28, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              brand.accentShadow(enabled: true, child: answer('Share usage', brand.Tone.accent, true)),
              const SizedBox(height: 8),
              answer('No thanks', brand.Tone.quiet, false),
              const SizedBox(height: 4),
              Center(
                child: TextButton(
                  onPressed: () => unawaited(openWhatIsCounted()),
                  child: Text('What’s shared', style: text.bodySmall!.copyWith(color: brand.fgSoft, fontWeight: FontWeight.w500)),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
