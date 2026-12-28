// Cloudflare's check that a person is here, in a browser: the page shows
// Turnstile's widget itself (web/human.dart), over its corner and only when
// Cloudflare wants a press, so the form has nothing of it.
import 'package:material_ui/material_ui.dart';

import 'web/human.dart';

/// Whether this platform shows the widget itself, not listenjar.com's page.
bool get turnstileEmbeds => true;

/// The newest token that isn't spent. Each works once and for 300 seconds.
final class TurnstileCheck extends ChangeNotifier {
  TurnstileCheck({required this.onInk});

  /// Whether the form is on ink.
  final bool onInk;

  /// The page shows the widget, not the form.
  double? get needed => null;

  Future<String?>? _asking;

  /// The unspent token, asking the widget when there is none; null when it
  /// has none to give.
  Future<String?> token() async {
    final token = await (_asking ??= humanToken());
    if (token == null) _asking = null;
    return token;
  }

  /// Uses up the token: the next is asked for when it's wanted.
  void spend() => _asking = null;

  void retry() => _asking = null;
}

/// Nothing: the widget is the page's.
final class TurnstileView extends StatelessWidget {
  const TurnstileView(this.check, {super.key});
  final TurnstileCheck check;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
