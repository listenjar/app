// Cloudflare's check that a person is here, in a browser: the page shows
// Turnstile's widget itself (web/human.dart), over its corner and only when
// Cloudflare wants a press, so the form has nothing of it but its failure.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'theme.dart' as brand;
import 'web/human.dart';

/// Whether this platform shows the widget itself, not listenjar.com's page.
bool get turnstileEmbeds => true;

/// The newest token that isn't spent. Each works once and for 300 seconds.
final class TurnstileCheck extends ChangeNotifier {
  Future<String?>? _asking;

  /// The widget couldn't run: offline, blocked, or Cloudflare refused.
  /// Cleared by [retry].
  bool failed = false;

  /// The unspent token, asking the widget when there is none; null when it
  /// has none to give.
  Future<String?> token({Duration timeout = const Duration(seconds: 60)}) async {
    final token = await (_asking ??= humanToken(timeout: timeout));
    if (token == null) {
      _asking = null;
      failed = true;
      notifyListeners();
    }
    return token;
  }

  /// Uses up the token: the next is asked for when it's wanted.
  void spend() => _asking = null;

  void retry() {
    failed = false;
    _asking = null;
    notifyListeners();
  }
}

/// What to do when the check fails; the widget itself is the page's.
final class TurnstileView extends StatelessWidget {
  const TurnstileView(this.check, {super.key});
  final TurnstileCheck check;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) => !check.failed
        ? const SizedBox.shrink()
        : Row(children: [
            Expanded(
              child: Text(
                'Cloudflare’s check didn’t load. Check your connection, then try again.',
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft),
              ),
            ),
            TextButton(
              style: p.button(brand.Tone.quiet, brand.ButtonSize.sm),
              onPressed: check.retry,
              child: const Text('Try again'),
            ),
          ]),
    );
  }
}
