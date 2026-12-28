// The system's web view, which flutter_tester has none of: a page the test
// moves where a listener's typing and Google's answers would, and the cookies
// it has by then; and what a page of listenjar.com's tells the app.
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

final class WebPage extends WebViewPlatform {
  /// The page being shown; null before any is.
  Uri? url;

  /// The cookies the web view holds.
  List<WebViewCookie> cookies = [];

  _Navigation? _navigation;
  final _channels = <String, void Function(JavaScriptMessage)>{};

  /// The page tells the app [message], as JSON, on its JavaScript [channel].
  void tells(String channel, Map<String, Object?> message) => _channels[channel]!(JavaScriptMessage(message: jsonEncode(message)));

  /// Takes the page to [to], holding [cookies] from then on.
  void goes(String to, {Map<String, String> cookies = const {}}) {
    this.cookies = [
      for (final MapEntry(:key, :value) in cookies.entries) WebViewCookie(name: key, value: value, domain: '.youtube.com'),
    ];
    url = Uri.parse(to);
    _navigation?.started?.call(to);
    _navigation?.finished?.call(to);
  }

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) => _Controller(this, params);
  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(PlatformNavigationDelegateCreationParams params) => _Navigation(params);
  @override
  PlatformWebViewCookieManager createPlatformCookieManager(PlatformWebViewCookieManagerCreationParams params) => _Cookies(this, params);
  @override
  PlatformWebViewWidget createPlatformWebViewWidget(PlatformWebViewWidgetCreationParams params) => _View(params);
}

final class _Controller extends PlatformWebViewController {
  _Controller(this._page, super.params) : super.implementation();
  final WebPage _page;

  @override
  Future<void> loadRequest(LoadRequestParams params) async => _page.goes('${params.uri}');
  @override
  Future<void> setPlatformNavigationDelegate(PlatformNavigationDelegate handler) async => _page._navigation = handler as _Navigation;
  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}
  @override
  Future<void> addJavaScriptChannel(JavaScriptChannelParams javaScriptChannelParams) async =>
    _page._channels[javaScriptChannelParams.name] = javaScriptChannelParams.onMessageReceived;
  @override
  Future<void> reload() async => _page.goes('${_page.url}');
  @override
  Future<String?> getUserAgent() async => 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko)';
  @override
  Future<void> setUserAgent(String? userAgent) async {}
  @override
  Future<void> clearCache() async {}
  @override
  Future<void> clearLocalStorage() async {}
}

final class _Navigation extends PlatformNavigationDelegate {
  _Navigation(super.params) : super.implementation();
  PageEventCallback? started;
  PageEventCallback? finished;

  @override
  Future<void> setOnPageStarted(PageEventCallback onPageStarted) async => started = onPageStarted;
  @override
  Future<void> setOnPageFinished(PageEventCallback onPageFinished) async => finished = onPageFinished;
  @override
  Future<void> setOnWebResourceError(WebResourceErrorCallback onWebResourceError) async {}
}

final class _Cookies extends PlatformWebViewCookieManager {
  _Cookies(this._page, super.params) : super.implementation();
  final WebPage _page;

  @override
  Future<bool> clearCookies() async {
    final had = _page.cookies.isNotEmpty;
    _page.cookies = [];
    return had;
  }

  @override
  Future<List<WebViewCookie>> getCookies(Uri url) async => _page.cookies;
}

final class _View extends PlatformWebViewWidget {
  _View(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
