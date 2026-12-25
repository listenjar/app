// Signing in to YouTube on Google's own page, in a window of the system's web
// view: YouTube has no other way in for an app like this one. The listener
// types nothing into Listenjar, which only takes youtube.com's cookies once
// the page comes back signed in (youtube_account.dart keeps them), then
// empties the web view, so that nobody finds the account in it.
//
// iPhone, iPad, the Mac and Android have a web view in the app
// (webview_flutter). Windows and Linux open a window of the runner's own, over
// `listenjar/youtube_sign_in`: WebView2's (windows/runner/youtube_sign_in.cpp)
// and WebKitGTK's (linux/runner/youtube_sign_in.cc), which a Linux may lack.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart' show WebKitWebViewController;

import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart' show androidCookies;
import 'log.dart';
import 'marks.dart';
import 'net.dart' show unreachable;
import 'os.dart';
import 'theme.dart' as brand;
import 'ui.dart' show Services;
import 'youtube.dart' show YouTubeSignInFailed;

final _log = Logger('youtube.signin');

/// Where the page starts, and where it comes back to, signed in.
const _start = 'https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fmusic.youtube.com%2F';
const _home = 'https://music.youtube.com/';

/// The cookie that says so: requests are signed with it.
final _signed = RegExp(r'(?:^|;\s*)SAPISID=[^;\s]');

const _channel = MethodChannel('listenjar/youtube_sign_in');

/// Whether the web view is in the app, rather than in a window of the runner's.
final _embeds = Platform.isIOS || Platform.isMacOS || Platform.isAndroid;

/// Opens the sign-in page over the app. Whether the listener signed in.
Future<bool> signInToYouTube(BuildContext context) async {
  final wide = MediaQuery.sizeOf(context).width >= 760;
  final signedIn = wide
    ? await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (context) {
          final p = brand.Surface.of(context);
          return Dialog(
            backgroundColor: p.panelSheet,
            clipBehavior: Clip.antiAlias,
            insetPadding: const EdgeInsets.all(24),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: 480, maxHeight: _embeds ? 720 : 300),
              child: const YouTubeSignInPage(),
            ),
          );
        },
      )
    : await Navigator.of(context, rootNavigator: true).push<bool>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => brand.bars(brand.Surface.of(context), child: const Scaffold(
          body: SafeArea(child: YouTubeSignInPage()),
        )),
      ));
  return signedIn ?? false;
}

/// How far signing in is.
sealed class _Step {
  const _Step();
}

/// The listener is on Google's page, now at [host], [loading] or not.
final class _OnPage extends _Step {
  const _OnPage(this.host, {required this.loading});
  final String host;
  final bool loading;
}

/// The page came back signed in: YouTube is asked whose account it is.
final class _Checking extends _Step {
  const _Checking();
}

final class _Failed extends _Step {
  const _Failed(this.message);
  final String message;
}

final class YouTubeSignInPage extends StatefulWidget {
  const YouTubeSignInPage({super.key});

  @override
  State<YouTubeSignInPage> createState() => _YouTubeSignInPageState();
}

final class _YouTubeSignInPageState extends State<YouTubeSignInPage> {
  final _life = CancellationToken();
  late final _youtube = Services.of(context).youtube;
  WebViewController? _page;
  _Step _step = _startStep;

  static final _startStep = _OnPage(Uri.parse(_start).host, loading: true);

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  @override
  void dispose() {
    _life.cancel();
    if (_page case final page?) {
      unawaited(_empty(page));
    } else {
      unawaited(_closeWindow());
    }
    super.dispose();
  }

  void _to(_Step step) {
    if (mounted) setState(() => _step = step);
  }

  Future<void> _open() async {
    _to(_startStep);
    try {
      _embeds ? await _openPage() : await _openWindow();
    } catch (e, stack) {
      _log.warning('Couldn’t open YouTube’s sign-in page', e, stack);
      _to(const _Failed('Couldn’t open YouTube’s sign-in page.'));
    }
  }

  Future<void> _openPage() async {
    final page = _page ?? await _newPage();
    // Another try, or one the app was closed over.
    await _empty(page);
    await page.setJavaScriptMode(JavaScriptMode.unrestricted);
    if (!Platform.isAndroid) await page.setUserAgent(_asSafari(await page.getUserAgent() ?? ''));
    await page.setNavigationDelegate(NavigationDelegate(
      onPageStarted: (url) => _at(url, loading: true),
      onPageFinished: (url) {
        _at(url, loading: false);
        if (url.startsWith(_home)) unawaited(_cameBack());
      },
      onWebResourceError: (error) {
        if (error.isForMainFrame ?? true) _log.info('The sign-in page didn’t load: ${error.errorType?.name} ${error.errorCode}');
      },
    ));
    if (!mounted) return;
    setState(() => _page = page);
    await page.loadRequest(Uri.parse(_start));
  }

  Future<WebViewController> _newPage() async {
    final page = WebViewController();
    // Google asks for a passkey first wherever the browser has them, and an
    // iPhone's or a Mac's web view says so, though they work only in a browser:
    // there it says no more (YouTubeSignIn.swift), and Google asks for the
    // password. Android's says so by itself.
    if (page.platform case WebKitWebViewController(:final webViewIdentifier)) {
      await _channel.invokeMethod<void>('hidePasskeys', webViewIdentifier);
    }
    return page;
  }

  void _at(String url, {required bool loading}) {
    if (_step is _OnPage) _to(_OnPage(Uri.tryParse(url)?.host ?? '', loading: loading));
  }

  Future<void> _cameBack() async {
    if (_step is! _OnPage) return;
    final cookie = Platform.isAndroid
      ? androidCookies(_home) ?? ''
      : [for (final c in await WebViewCookieManager().getCookies(domain: Uri.parse(_home))) '${c.name}=${c.value}'].join('; ');
    // On its home page as nobody yet: the listener goes on from there.
    if (!_signed.hasMatch(cookie)) return;
    await _signIn(cookie);
  }

  Future<void> _openWindow() async {
    final String? cookie;
    try {
      cookie = await _channel.invokeMethod<String>('open', {'url': _start, 'home': _home, 'title': 'Sign in to YouTube'});
    } on PlatformException catch (e) {
      _log.info('No web view to sign in with', e);
      return _to(_Failed(Platform.isLinux
        ? 'Signing in to YouTube needs WebKitGTK. Install it (libwebkit2gtk-4.1-0 on Ubuntu and Debian, webkit2gtk4.1 on Fedora, webkit2gtk-4.1 on Arch), then try again.'
        : 'Signing in to YouTube needs Microsoft Edge WebView2. Install it from microsoft.com, then try again.'));
    }
    if (!mounted) return;
    // The listener closed it.
    if (cookie == null) return Navigator.of(context).pop(false);
    await _signIn(cookie);
  }

  Future<void> _closeWindow() async {
    try {
      await _channel.invokeMethod<void>('close');
    } on MissingPluginException {
      // No runner, so no window of its.
    }
  }

  Future<void> _signIn(String cookie) async {
    if (_step is _Checking) return;
    _to(const _Checking());
    try {
      await _youtube.signIn(cookie, _life.merge(TimeoutCancellationToken(const Duration(seconds: 30))));
      if (mounted) Navigator.of(context).pop(true);
    } on CancelledException {
      _to(const _Failed('YouTube took too long to answer. Try again.'));
    } on YouTubeSignInFailed {
      _to(const _Failed('YouTube didn’t sign you in. Try again.'));
    } catch (e, stack) {
      _log.warning('Couldn’t sign in to YouTube', e, stack);
      _to(_Failed(unreachable(e) ? 'Couldn’t reach YouTube. Check your connection, then try again.' : 'Couldn’t sign in to YouTube. Try again.'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return Column(children: [
      _header(context),
      Expanded(
        child: switch (_step) {
          _OnPage(:final loading) => switch (_page) {
            final page? => Stack(children: [
              Positioned.fill(child: WebViewWidget(controller: page)),
              if (loading)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(minHeight: 2, color: p.link, backgroundColor: const Color(0x00000000)),
                ),
            ]),
            null when _embeds => const SizedBox.shrink(),
            null => _said(context, 'Sign in to YouTube in the window that opened.', busy: true),
          },
          _Checking() => _said(context, 'Signing in…', busy: true),
          _Failed(:final message) => _said(context, message),
        },
      ),
    ]);
  }

  Widget _header(BuildContext context) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final host = switch (_step) {
      _OnPage(:final host) when _embeds && host.isNotEmpty => host,
      _ => null,
    };
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 8, 8, 8),
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Text('Sign in to YouTube', style: text.titleMedium!.copyWith(fontSize: 15)),
            // Whose page the password goes into.
            if (host != null)
              Row(children: [
                GlyphIcon(Glyphs.lock, size: 13, color: p.fgSoft),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(host, maxLines: 1, overflow: TextOverflow.ellipsis, style: text.bodySmall!.copyWith(color: p.fgSoft)),
                ),
              ]),
          ]),
        ),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Close',
          constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
          onPressed: () => Navigator.of(context).pop(false),
          icon: GlyphIcon(Glyphs.close, size: 20, color: p.fgSoft),
        ),
      ]),
    );
  }

  Widget _said(BuildContext context, String message, {bool busy = false}) {
    final p = brand.Surface.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (busy) ...[
            SizedBox.square(dimension: 26, child: CircularProgressIndicator(strokeWidth: 2.4, color: p.link)),
            const SizedBox(height: 18),
          ],
          Text(message, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium!.copyWith(color: p.fg)),
          if (!busy) ...[
            const SizedBox(height: 18),
            TextButton(
              style: p.button(brand.Tone.accent, brand.ButtonSize.md),
              onPressed: () => unawaited(_open()),
              child: const Text('Try again'),
            ),
          ],
        ]),
      ),
    );
  }
}

/// The system web view's user agent, as Safari has it: Google turns away a
/// web view that doesn't say which browser it is.
String _asSafari(String agent) => agent.contains('Safari/')
  ? agent
  : agent.contains('Mobile/')
  ? '${agent.replaceFirst('Mobile/', 'Version/26.0 Mobile/')} Safari/604.1'
  : '$agent Version/26.0 Safari/605.1.15';

/// Leaves nothing of the account in the web view. Its cookies are this
/// device's copy: YouTube keeps the listener signed in here.
Future<void> _empty(WebViewController page) async {
  for (final clear in [() => WebViewCookieManager().clearCookies(), page.clearLocalStorage, page.clearCache]) {
    try {
      await clear();
    } catch (e) {
      _log.info('Couldn’t empty the sign-in page’s web view', e);
    }
  }
}
