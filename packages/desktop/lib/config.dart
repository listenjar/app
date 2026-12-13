import 'package:flutter/foundation.dart';

/// Everything the app needs to know about its environment: where the
/// Listenjar API (public.yaml) is, the website it signs in through, and where
/// the podcasts Listenjar hosts have their feeds (links.dart's addresses).
/// Besides these the app reaches only podcast hosts, Apple's podcast
/// directory, YouTube, to count its use [currentAnalytics], and for its own
/// patches Shorebird (patches.dart; README.md). What goes wrong it tells
/// [currentErrors], from a release (diagnostics.dart): no other tracing or
/// crash reports.
typedef Config = ({Uri api, Uri web, Uri rss});

/// Release and profile builds.
final prodConfig = (
  api: Uri.parse('https://api.listenjar.com'),
  web: Uri.parse('https://listenjar.com'),
  rss: Uri.parse('https://rss.listenjar.com'),
);

/// Debug builds: the backend's and the website's local dev servers, and the
/// backend's RSS through cloudflare-cache (`moon run dev` in the listenjar
/// monorepo; its RSS_PUBLIC_URL).
final devConfig = (
  api: Uri.parse('http://localhost:8787'),
  web: Uri.parse('http://localhost:3000'),
  rss: Uri.parse('http://localhost:8085/rss'),
);

// The same switch as the token's storage (signin.dart), [appScheme] and each
// platform's app ID: a debug build is a separate app from a release.
Config currentConfig() {
  // A build told where its servers are: a release build of the web app against
  // the local dev servers, say (`--dart-define=LISTENJAR_API=http://localhost:8787`).
  const api = String.fromEnvironment('LISTENJAR_API');
  const web = String.fromEnvironment('LISTENJAR_WEB');
  const rss = String.fromEnvironment('LISTENJAR_RSS');
  final config = kDebugMode ? devConfig : prodConfig;
  return (
    api: api.isEmpty ? config.api : Uri.parse(api),
    web: web.isEmpty ? config.web : Uri.parse(web),
    rss: rss.isEmpty ? config.rss : Uri.parse(rss),
  );
}

/// Where the app tells what went wrong in it (diagnostics.dart): Listenjar's
/// own error tracker, for a release; a build from source reports nothing
/// (main.dart). Another tracker: `--dart-define=LISTENJAR_ERRORS=http://localhost:8791`. No release is
/// given this define: Shorebird refuses a patch whose defines differ from its
/// release's (tool/build.ts).
Uri? currentErrors() {
  const given = String.fromEnvironment('LISTENJAR_ERRORS');
  if (given.isNotEmpty) return Uri.parse(given);
  return kReleaseMode ? Uri.parse('https://kaput.listenjar.com') : null;
}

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
