// YouTube for UI tests, as far as YouTube.js needs it to start a session and
// search: every query finds [YouTubeHost.videos], in the shape YouTube's
// search answers in. Nothing else of YouTube is here.
import 'dart:convert';
import 'dart:io';

final class YouTubeHost {
  YouTubeHost._(this._server);

  final HttpServer _server;
  int get port => _server.port;

  /// What any query finds.
  final videos = <({String id, String title, String channel, String length})>[];

  /// Queries asked, in order.
  final queries = <String>[];

  /// While true, searches fail.
  bool down = false;

  static Future<YouTubeHost> start() async {
    final host = YouTubeHost._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    host._server.listen(host._answer);
    return host;
  }

  Future<void> close() => _server.close(force: true);

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final body = await utf8.decodeStream(request);

    Future<void> json(Object? value, {String prefix = ''}) {
      response.headers.contentType = ContentType.json;
      response.write('$prefix${jsonEncode(value)}');
      return response.close();
    }

    switch (request.uri.path) {
      case '/sw.js_data':
        return json([
          [null, null, [[_device()], 'key']],
        ], prefix: ")]}'\n");
      case '/youtubei/v1/config':
        return json(const {'responseContext': <String, Object?>{}});
      case '/youtubei/v1/search' when !down:
        queries.add((jsonDecode(body) as Map<String, Object?>)['query']! as String);
        return json(_found());
      default:
        response.statusCode = down ? HttpStatus.internalServerError : HttpStatus.notFound;
        return response.close();
    }
  }

  /// The session's client, by YouTube's positions.
  static List<Object?> _device() => List.filled(108, null)
    ..[0] = 'en'
    ..[1] = 'US'
    ..[13] = 'CgtVSXRlc3QxMjM0NSiA'
    ..[16] = '2.20261128.00.00'
    ..[17] = 'Macintosh'
    ..[18] = '10_15_7'
    ..[61] = ['']
    ..[86] = 'Chrome'
    ..[87] = '140.0.0.0';

  Map<String, Object?> _found() => {
    'estimatedResults': '${videos.length}',
    'contents': {
      'twoColumnSearchResultsRenderer': {
        'primaryContents': {
          'sectionListRenderer': {
            'contents': [
              {
                'itemSectionRenderer': {
                  'contents': [for (final v in videos) _video(v)],
                },
              },
            ],
          },
        },
      },
    },
  };

  static Map<String, Object?> _video(({String id, String title, String channel, String length}) v) {
    Map<String, Object?> text(String text) => {
      'runs': [{'text': text}],
    };
    return {
      'videoRenderer': {
        'videoId': v.id,
        'thumbnail': {'thumbnails': <Object?>[]},
        'title': text(v.title),
        'ownerText': text(v.channel),
        'longBylineText': text(v.channel),
        'shortViewCountText': {'simpleText': '1M views'},
        'lengthText': {'simpleText': v.length},
        // Without it, YouTube.js takes it for live.
        'thumbnailOverlays': [
          {'thumbnailOverlayTimeStatusRenderer': {'text': {'simpleText': v.length}, 'style': 'DEFAULT'}},
        ],
        'showActionMenu': false,
      },
    };
  }
}
