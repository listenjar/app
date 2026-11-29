// A podcast's host for UI tests: shows of one episode each, whose audio
// nobody fetches (silent_player.dart).
import 'dart:io';

final class PodcastHost {
  PodcastHost._(this._server);

  static const show = 'A quiet show';
  static const episode = 'Ten minutes of nothing';

  final HttpServer _server;

  Uri get feed => feedOf(show);

  /// The feed of a show titled [title].
  Uri feedOf(String title) => Uri.http('localhost:${_server.port}', '/feed.xml', {'title': title});

  static Future<PodcastHost> start() async {
    final host = PodcastHost._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    host._server.listen(host._answer);
    return host;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) {
    final response = request.response;
    if (request.uri.path != '/feed.xml') {
      response.statusCode = HttpStatus.notFound;
      return response.close();
    }
    response.headers.contentType = ContentType('application', 'rss+xml', charset: 'utf-8');
    response.write('''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>${request.uri.queryParameters['title']}</title><description>Silence.</description>
<item><title>$episode</title><guid>1</guid><pubDate>Sat, 28 Nov 2026 12:00:00 GMT</pubDate>
<enclosure url="http://localhost:${_server.port}/silence.mp3" type="audio/mpeg" length="1"/></item>
</channel></rss>'''.trim());
    return response.close();
  }
}
