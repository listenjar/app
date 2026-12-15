// A browser has no runner to hold links (shared_links_native.dart): the
// page's own address brings one instead, as `?url=…`, from listenjar.com's
// link forms, "Get this as a podcast" and plan buttons.
import 'package:web/web.dart' as web;

void listenAndroidLinks(void Function(String link) take) {}

void listenIOSLinks(void Function(String link) take) {}

bool androidOpensYouTube() => false;

bool androidYouTubeHasLinks() => false;

void openAndroidLinkSettings({required bool youTube, String? hint}) {}

/// The link the page's address carries, once: it leaves the address bar, so
/// a reload doesn't open it again. A link typed without a scheme
/// (`youtube.com/@name`) gets `https://`.
void takePageLink(void Function(String link) take) {
  final url = Uri.parse(web.window.location.href);
  final link = url.queryParameters['url']?.trim();
  if (link == null) return;
  final rest = {...url.queryParameters}..remove('url');
  web.window.history.replaceState(null, '', [
    url.path,
    if (rest.isNotEmpty) '?${Uri(queryParameters: rest).query}',
    if (url.hasFragment) '#${url.fragment}',
  ].join());
  if (link.isNotEmpty) take(link.contains('://') ? link : 'https://$link');
}
