// A podcast's host for UI tests: shows of one episode each, whose audio
// and video nobody fetches (harness/silent_player.dart, silent_picture.dart).
import 'dart:convert' show HtmlEscape;
import 'dart:io';

import 'serve.dart';

const _path = '/feed.xml';
const _audio = '/silence.mp3';
const _video = '/silence';

/// Every show's one episode.
const episodeTitle = 'Ten minutes of nothing';

/// The feed, at the host on [port], of a show titled [title], whose page is
/// [link]; its episode has [video] too, if so.
Uri feedAt(int port, String title, {String? link, bool video = false}) =>
  Uri.http('localhost:$port', _path, {'title': title, 'link': ?link, if (video) 'video': 'true'});

/// Every episode's audio, at the host on [port].
Uri audioAt(int port) => Uri.http('localhost:$port', _audio);

Future<HttpServer> servePodcasts(List<String> unknown) => serve('podcasts', unknown, (request) async {
  // Asked for chapters (chapters.dart), or a connection to play it on
  // (stream_server.dart): there's nothing to it.
  if (request.uri.path == _audio || request.uri.path.startsWith('$_video-')) return status(request, HttpStatus.notFound);
  final title = request.uri.queryParameters['title'];
  if (request.method != 'GET' || request.uri.path != _path || title == null) return false;
  final link = request.uri.queryParameters['link'];
  final port = request.connectionInfo!.localPort;
  const escape = HtmlEscape();
  return write(request, ContentType('application', 'rss+xml', charset: 'utf-8'), '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>${escape.convert(title)}</title><description>Silence.</description>
${link == null ? '' : '<link>${escape.convert(link)}</link>'}
<item><title>$episodeTitle</title><guid>1</guid><pubDate>Sat, 28 Nov 2026 12:00:00 GMT</pubDate>
<enclosure url="${audioAt(port)}" type="audio/mpeg" length="1"/>
${[if (request.uri.queryParameters.containsKey('video')) for (final height in const [360, 1080]) '''
<podcast:alternateEnclosure type="video/mp4" length="1" height="$height">
<podcast:source uri="http://localhost:$port$_video-$height.mp4"/></podcast:alternateEnclosure>'''].join()}</item>
</channel></rss>'''.trim());
});
