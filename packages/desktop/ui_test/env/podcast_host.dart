// A podcast's host for UI tests: shows of one episode each unless asked for
// more, whose audio and video nobody fetches (harness/silent_player.dart, silent_picture.dart).
// It answers for Apple's directory too, which finds those shows and their
// episodes by what [searchFor] says, and nothing else; its chart is empty.
import 'dart:convert' show HtmlEscape;
import 'dart:io';

import 'serve.dart';

const _path = '/feed.xml';
const _audio = '/silence.mp3';
const _video = '/silence';

/// Every show's first episode.
const episodeTitle = 'Ten minutes of nothing';

/// The feed, at the host on [port], of a show titled [title], whose page is
/// [link], with as many [episodes], which have [video] too, if so.
Uri feedAt(int port, String title, {String? link, bool video = false, int episodes = 1}) => Uri.http('localhost:$port', _path, {
  'title': title, 'link': ?link, if (video) 'video': 'true', if (episodes != 1) 'episodes': '$episodes',
});

/// Every episode's audio, at the host on [port].
Uri audioAt(int port) => Uri.http('localhost:$port', _audio);

/// What to search Apple's directory for to find the show titled [title] and
/// its episode; [gone], an episode its feed no longer has. A show's title
/// alone finds nothing: the app looks every show up by it.
String searchFor(String title, {bool gone = false}) => '${gone ? _gone : _about}$title';

const _about = 'about ';
const _gone = 'once about ';

/// Apple's answer to a search.
Map<String, Object?> _search(int port, Map<String, String> query) {
  final term = query['term'] ?? '';
  final gone = term.startsWith(_gone);
  if (!gone && !term.startsWith(_about)) return {'results': const <Object>[]};
  final title = term.substring(gone ? _gone.length : _about.length);
  final feed = '${feedAt(port, title)}';
  return {
    'results': [
      if (query['entity'] == 'podcastEpisode')
        {
          'wrapperType': 'podcastEpisode', 'trackId': title.hashCode, 'trackName': gone ? 'Ten minutes lost' : episodeTitle,
          'collectionName': title, 'feedUrl': feed, 'episodeGuid': gone ? 'gone' : '1',
          'releaseDate': '2026-11-28T12:00:00Z', 'trackTimeMillis': 600000,
        }
      else if (!gone)
        {'collectionId': title.hashCode, 'collectionName': title, 'artistName': 'Nobody', 'feedUrl': feed, 'trackCount': 1},
    ],
  };
}

Future<HttpServer> servePodcasts(List<String> unknown) => serve('podcasts', unknown, (request) async {
  // Asked for chapters (chapters.dart), or a connection to play it on
  // (stream_server.dart): there's nothing to it.
  if (request.uri.path == _audio || request.uri.path.startsWith('$_video-')) return status(request, HttpStatus.notFound);
  if (request.method == 'GET' && request.uri.path == '/search') {
    return json(request, _search(request.connectionInfo!.localPort, request.uri.queryParameters));
  }
  if (request.method == 'GET' && request.uri.path.contains('/rss/toppodcasts/')) return json(request, {'feed': <String, Object?>{}});
  final title = request.uri.queryParameters['title'];
  if (request.method != 'GET' || request.uri.path != _path || title == null) return false;
  final link = request.uri.queryParameters['link'];
  final episodes = int.parse(request.uri.queryParameters['episodes'] ?? '1');
  final port = request.connectionInfo!.localPort;
  const escape = HtmlEscape();
  return write(request, ContentType('application', 'rss+xml', charset: 'utf-8'), '''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>${escape.convert(title)}</title><description>Silence.</description>
${link == null ? '' : '<link>${escape.convert(link)}</link>'}
${[for (var i = 1; i <= episodes; i++) '''
<item><title>$episodeTitle${i == 1 ? '' : ', again $i'}</title><guid>$i</guid><pubDate>Sat, 28 Nov 2026 12:00:00 GMT</pubDate>
<enclosure url="${audioAt(port)}" type="audio/mpeg" length="1"/>
${[if (request.uri.queryParameters.containsKey('video')) for (final height in const [360, 1080]) '''
<podcast:alternateEnclosure type="video/mp4" length="1" height="$height">
<podcast:source uri="http://localhost:$port$_video-$height.mp4"/></podcast:alternateEnclosure>'''].join()}</item>'''].join()}
</channel></rss>'''.trim());
});
