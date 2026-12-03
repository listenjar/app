// Flutter's loader, without its service worker settings: Flutter's own worker
// is deprecated and only unregisters whatever serves the page, which here is
// the app's (sw.js; lib/web/stream_host.dart registers it).
{{flutter_js}}
{{flutter_build_config}}
_flutter.loader.load();
