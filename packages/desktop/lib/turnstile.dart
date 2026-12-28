// Cloudflare Turnstile for signing up by email and asking for a password link
// (public.yaml's /desktop/signups and /desktop/password-resets check its
// token): the same widget as listenjar.com's sign-up. Turnstile runs only on a page of the widget's own hostname, so the
// app loads listenjar.com/auth/app-check, which holds nothing but the widget: in a
// WebView on macOS, iOS and Android, where the page hands each token over
// the `ListenjarTurnstile` JavaScript channel. The WebView is in the form, a
// point tall, so that the system runs its page, and grows to the widget's
// size only when the page says that Cloudflare wants the person to press
// something. Windows and Linux have no
// WebView the app ships with, so there the page opens in the browser and
// hands the token to the app's loopback address instead (signin.dart's
// turnstileInBrowser), like signing in with Google.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'config.dart';
import 'os.dart';
import 'theme.dart' as brand;

/// Whether this platform shows the widget in a WebView.
bool get turnstileEmbeds => !kIsWeb && (Platform.isMacOS || Platform.isIOS || Platform.isAndroid);

/// The page in its WebView, and the newest token it gave that isn't spent.
/// Each token works once and for 300 seconds.
final class TurnstileCheck extends ChangeNotifier {
  TurnstileCheck({required this.onInk}) {
    unawaited(_load());
  }

  /// Whether the form is on ink: the page draws for it, the widget included.
  final bool onInk;

  late final WebViewController controller = WebViewController()
    ..setJavaScriptMode(JavaScriptMode.unrestricted)
    ..addJavaScriptChannel('ListenjarTurnstile', onMessageReceived: (message) => _heard(message.message));

  String? _token;
  final _waiting = <Completer<String>>[];

  /// The widget couldn't run: offline, blocked, or Cloudflare refused this
  /// WebView. Cleared by [retry].
  bool failed = false;

  /// How tall the widget is while Cloudflare wants the person to press
  /// something in it; null while it doesn't, and stays out of sight.
  double? needed;

  bool _gone = false;

  Future<void> _load() async {
    // What's under it shows through while the page loads. WKWebView on macOS
    // has no transparent background; the page then has the form's own colour.
    try {
      await controller.setBackgroundColor(const Color(0x00000000));
    } on UnimplementedError {
      // macOS
    }
    await controller.loadRequest(currentConfig().web.resolve('/auth/app-check').replace(
      queryParameters: {'box': 'when-needed', 'theme': onInk ? 'dark' : 'light'},
    ));
  }

  @override
  void dispose() {
    _gone = true;
    super.dispose();
  }

  void _heard(String raw) {
    if (_gone) return;
    final message = switch (_decode(raw)) {
      final Map<String, Object?> map => map,
      _ => const <String, Object?>{},
    };
    switch (message) {
      case {'token': final String token} when token.isNotEmpty:
        _token = token;
        failed = false;
        for (final waiting in _waiting) {
          waiting.complete(token);
        }
        _waiting.clear();
      case {'expired': true}:
        _token = null;
      case {'needed': true, 'height': final num height}:
        needed = height.toDouble();
        failed = false;
      case {'error': _}:
        failed = true;
    }
    notifyListeners();
  }

  static Object? _decode(String raw) {
    try {
      return jsonDecode(raw);
    } on FormatException {
      return null;
    }
  }

  /// The unspent token, waiting for the widget when it has none: 20 seconds,
  /// or a few minutes once it wants the person. Null when it gives none.
  Future<String?> token() async {
    if (_token case final token?) return token;
    final waiting = Completer<String>();
    _waiting.add(waiting);
    try {
      return await waiting.future.timeout(const Duration(seconds: 20), onTimeout: () => needed == null
        ? throw TimeoutException('No word from Cloudflare')
        : waiting.future.timeout(const Duration(minutes: 3)));
    } on TimeoutException {
      return null;
    } finally {
      _waiting.remove(waiting);
    }
  }

  /// Uses up the token, and asks the page for the next.
  void spend() {
    _token = null;
    _again();
  }

  /// Loads the page again after it failed.
  void retry() {
    failed = false;
    _again();
  }

  void _again() {
    if (_gone) return;
    needed = null;
    notifyListeners();
    unawaited(controller.reload());
  }
}

/// The page, out of sight until Cloudflare wants the person: then its widget,
/// sized as Turnstile draws it. And what to do when it fails.
final class TurnstileView extends StatelessWidget {
  const TurnstileView(this.check, {super.key});
  final TurnstileCheck check;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ListenableBuilder(
      listenable: check,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Semantics(
          label: check.needed == null ? null : 'Cloudflare’s check that you’re a person',
          liveRegion: check.needed != null,
          child: ExcludeSemantics(
            excluding: check.needed == null,
            child: Padding(
              padding: EdgeInsets.only(top: check.needed == null ? 0 : 14),
              child: SizedBox(
                height: check.needed ?? 1,
                // Next to nothing, not nothing: what isn't painted at all
                // leaves the window, and its page stops. In full, a line of
                // the page's ground would show on the plans sheet's gradient.
                child: Opacity(
                  opacity: check.needed == null ? 0.01 : 1,
                  child: WebViewWidget(controller: check.controller),
                ),
              ),
            ),
          ),
        ),
        if (check.failed)
          Row(children: [
            Expanded(
              child: Text(
                'Cloudflare’s check didn’t load. Check your connection, then try again.',
                style: Theme.of(context).textTheme.bodySmall!.copyWith(color: p.fgSoft),
              ),
            ),
            const SizedBox(width: 12),
            TextButton(
              style: p.button(brand.Tone.quiet),
              onPressed: check.retry,
              child: const Text('Try again'),
            ),
          ]),
      ]),
    );
  }
}
