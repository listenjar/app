import 'package:flutter/foundation.dart';

/// Everything the app needs to know about its environment: where the
/// Listenjar API (public.yaml) is, and the website it signs in through.
/// Besides these the app reaches only podcast hosts, Apple's podcast
/// directory, YouTube, to count its use [currentAnalytics], and for its own
/// patches Shorebird (patches.dart; README.md): no tracing or crash reports.
typedef Config = ({Uri api, Uri web});

/// Release and profile builds.
final prodConfig = (api: Uri.parse('https://api.listenjar.com'), web: Uri.parse('https://listenjar.com'));

/// Debug builds: the backend's and the website's local dev servers
/// (`moon run dev` in the listenjar monorepo).
final devConfig = (api: Uri.parse('http://localhost:8787'), web: Uri.parse('http://localhost:3000'));

// The same switch as the token's storage (signin.dart), [appScheme] and each
// platform's app ID: a debug build is a separate app from a release.
Config currentConfig() => kDebugMode ? devConfig : prodConfig;

/// The duckfunnel (duckfunnel.yaml) that counts the app's use
/// (analytics.dart), and the client it's counted as.
typedef AnalyticsClient = ({Uri url, String id, String secret});

/// Only a release has one: GitHub Actions builds it in
/// (.github/workflows/release.yaml) as `https://<id>:<secret>@<host>`. A build
/// from source counts nothing, unless given one of its own.
AnalyticsClient? currentAnalytics() {
  const given = String.fromEnvironment('LISTENJAR_ANALYTICS');
  if (given.isEmpty) return null;
  final url = Uri.parse(given);
  final [id, secret] = url.userInfo.split(':');
  return (url: url.replace(userInfo: ''), id: id, secret: secret);
}

/// The URL scheme the app opens on: the sign-in callback page in the browser
/// links to `<scheme>://sign-in` to bring the app back to the front. Debug
/// builds register their own, so a dev build and an installed release don't
/// take each other's links; the platform runners pick the same one per build.
const appScheme = kDebugMode ? 'listenjar-dev' : 'listenjar';
