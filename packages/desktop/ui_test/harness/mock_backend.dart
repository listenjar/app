// Listenjar's backend for UI tests: the operations of public.yaml the tests
// use, answered from memory in the models generated from it (lib/backend),
// so an answer that isn't in the contract doesn't compile. An operation it
// doesn't have answers 501 and fails the test (harness.dart): add it here.
import 'dart:convert';
import 'dart:io';

import 'package:desktop/backend/models.dart';

final class MockBackend {
  MockBackend._(this._server);

  final HttpServer _server;
  int get port => _server.port;

  /// Accounts, their passwords and feeds, by email.
  final _accounts = <String, ({User user, String password, List<Feed> feeds})>{};

  /// Whose each token is, by email.
  final _sessions = <String, String>{};

  /// Every request answered, as `POST /desktop/password`.
  final requests = <String>[];

  /// What was asked of it that it doesn't do.
  final unknown = <String>[];

  static Future<MockBackend> start() async {
    final backend = MockBackend._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    backend._server.listen(backend._answer);
    return backend;
  }

  Future<void> close() => _server.close(force: true);

  /// Makes an account that signs in with [password].
  User account({required String email, required String password, Plan plan = Plan.free, List<Feed> feeds = const []}) {
    final user = User(id: 'user-${_accounts.length + 1}', email: email, name: '', plan: plan);
    _accounts[email] = (user: user, password: password, feeds: feeds);
    return user;
  }

  Future<void> _answer(HttpRequest request) async {
    final response = request.response;
    final operation = '${request.method} ${request.uri.path}';
    requests.add(operation);
    final body = await utf8.decodeStream(request);
    final token = request.headers.value(HttpHeaders.authorizationHeader)?.replaceFirst('Bearer ', '');
    final account = _accounts[_sessions[token]];

    Future<void> status(int code) {
      response.statusCode = code;
      return response.close();
    }

    Future<void> json(PublicJsonValue value) {
      response.headers.contentType = ContentType.json;
      response.write(jsonEncode(value.toJson()));
      return response.close();
    }

    switch (operation) {
      case 'POST /desktop/password':
        final asked = PasswordSignIn.fromJson(jsonDecode(body));
        final known = _accounts[asked.email];
        if (known == null || known.password != asked.password) return status(HttpStatus.unauthorized);
        final session = Session(token: 'token-${_sessions.length + 1}', user: known.user);
        _sessions[session.token] = asked.email;
        return json(session);
      case 'GET /me' || 'POST /logout' || 'GET /me/feeds' || 'GET /me/feeds/events' when account == null:
        return status(HttpStatus.unauthorized);
      case 'GET /me':
        return json(account!.user);
      case 'POST /logout':
        _sessions.remove(token);
        return status(HttpStatus.noContent);
      case 'GET /me/feeds':
        return json(FeedList(feeds: account!.feeds));
      case 'GET /me/feeds/events':
        // The list now; the stream then stays open.
        response
          ..bufferOutput = false
          ..headers.contentType = ContentType('text', 'event-stream', charset: 'utf-8')
          ..write('data: ${jsonEncode(FeedList(feeds: account!.feeds).toJson())}\n\n');
      default:
        unknown.add(operation);
        return status(HttpStatus.notImplemented);
    }
  }
}
