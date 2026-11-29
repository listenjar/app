// A podcast's host for UI tests: shows of one episode each, whose audio
// nobody fetches (harness/silent_player.dart).
import 'dart:convert' show HtmlEscape;
import 'dart:io';

import 'serve.dart';

const _path = '/feed.xml';
const _audio = '/silence.mp3';

/// Every show's one episode.
const episodeTitle = 'Ten minutes of nothing';

/// The feed, at the host on [port], of a show titled [title], whose page is
/// [link].
Uri feedAt(int port, String title, {String? link}) =>
  Uri.http('localhost:$port', _path, {'title': title, 'link': ?link});

Future<HttpServer> servePodcasts(List<String> unknown) => serve('podcasts', unknown, (request) async {
  // Asked for chapters (chapters.dart), which it has none of.
  if (request.uri.path == _audio) return status(request, HttpStatus.notFound);
  final title = request.uri.queryParameters['title'];
  if (request.method != 'GET' || request.uri.path != _path || title == null) return false;
  final link = request.uri.queryParameters['link'];
  const escape = HtmlEscape();
  return write(request, ContentType('application', 'rss+xml', charset: 'utf-8'), '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>${escape.convert(title)}</title><description>Silence.</description>
${link == null ? '' : '<link>${escape.convert(link)}</link>'}
<item><title>$episodeTitle</title><guid>1</guid><pubDate>Sat, 28 Nov 2026 12:00:00 GMT</pubDate>
<enclosure url="http://localhost:${request.connectionInfo!.localPort}$_audio" type="audio/mpeg" length="1"/></item>
</channel></rss>'''.trim());
});
