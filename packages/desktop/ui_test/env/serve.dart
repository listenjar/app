// What every mock is: an HTTP server on a free port of this machine, which
// answers what it knows and notes the rest.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Serves [answer], which is false for a request the mock doesn't have: that
/// answers 501 and goes to [unknown], as does one [answer] throws on.
Future<HttpServer> serve(String name, List<String> unknown, Future<bool> Function(HttpRequest request) answer) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) => unawaited(() async {
    final what = '$name: ${request.method} ${request.uri}';
    try {
      if (await answer(request)) return;
      unknown.add(what);
      await status(request, HttpStatus.notImplemented);
    } on HttpException catch (_) {
      // The app went away.
    } on SocketException catch (_) {
      // The app went away.
    } catch (e, stack) {
      unknown.add('$what: $e\n$stack');
      await request.response.close().then<void>((_) {}, onError: (_) {});
    }
  }()));
  return server;
}

Future<bool> status(HttpRequest request, int code) async {
  request.response.statusCode = code;
  await request.response.close();
  return true;
}

Future<bool> json(HttpRequest request, Object? value) => write(request, ContentType.json, jsonEncode(value));

Future<bool> write(HttpRequest request, ContentType type, String body) async {
  request.response
    ..headers.contentType = type
    ..write(body);
  await request.response.close();
  return true;
}
