// Asks to count the app's use, once, over the window, only where the law wants
// it asked (analytics.dart): what's counted, what never is, and where to turn
// it off, in the words the Settings switch uses. Either answer is one press,
// the same size and look; left without one, by Android's back, nothing is
// counted and the next start asks again.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import 'config.dart';
import 'marks.dart';
import 'theme.dart' as brand;
import 'ui.dart';

/// What Share usage counts, and what it never does: the prompt's and the
/// Settings switch's words.
const whatIsCounted = 'how often the app is used, never what you play, follow or search';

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
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    // Neither answer is the one to press.
    Widget answer(String label, bool yes) => Expanded(
      child: TextButton(
        style: p.button(brand.Tone.quiet),
        onPressed: () => Navigator.pop(context, yes),
        child: Text(label),
      ),
    );
    return Dialog(
      backgroundColor: p.sheet,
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
                  child: Text('Share usage?', textAlign: TextAlign.center, style: text.titleLarge!.copyWith(fontSize: 24)),
                ),
                const SizedBox(height: 8),
                Text(
                  'Lets Listenjar count $whatIsCounted. Turn it off any time in Settings.',
                  textAlign: TextAlign.center,
                  style: text.bodyMedium!.copyWith(color: p.fgSoft),
                ),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(28, 22, 28, 10),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [answer('Don’t share', false), const SizedBox(width: 10), answer('Share', true)]),
              const SizedBox(height: 4),
              Center(
                child: TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
                  onPressed: () => unawaited(openWhatIsCounted()),
                  child: Text('What’s shared', style: text.bodySmall!.copyWith(color: p.fgSoft, fontWeight: FontWeight.w500)),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
