// Telling a network that isn't there from a server that said no, and from a
// connection that died without a word.
import 'dart:async';
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:http/http.dart' as http;
import 'package:youtubei/youtubei.dart' show InnertubeError;

/// Whether [error] says the server couldn't be reached at all: no network,
/// a lookup that failed, a connection dropped or timed out, YouTube.js's
/// requests too. Dart's `_NativeSocket.startConnect` also surfaces a bare
/// [OSError] (e.g. `EBADF` on iOS after suspend/resume) instead of wrapping it
/// in [SocketException]. Nothing is wrong with what was asked for; it works
/// again once the network is back.
bool unreachable(Object? error) => switch (error) {
  SocketException() || OSError() || TlsException() || HttpException() || TimeoutException() || http.ClientException() => true,
  InnertubeError(:final cause?) => unreachable(cause),
  _ => false,
};

/// How long a server may say nothing, once asked, before its connection is
/// taken for dead. A phone that slept, or moved to another network or VPN,
/// keeps connections nothing comes over any more, and waiting for one to fail
/// takes forever: nothing is left to fail.
Duration silence = const Duration(seconds: 10);

/// Closes [http]'s connections that wait for a request: after one died, or the
/// app slept, the rest are no better, and each would be tried in turn.
void closeIdle(HttpClient http) {
  final keep = http.idleTimeout;
  if (keep == _atOnce) return;
  http.idleTimeout = _atOnce;
  Timer(const Duration(milliseconds: 20), () => http.idleTimeout = keep);
}

const _atOnce = Duration(milliseconds: 1);

/// Asks [http] for [url]; a redirect is the answer unless it [followRedirects].
/// A server that doesn't answer within [silence] throws a TimeoutException;
/// read what it answers with [audible]. Cancelled while its connection opens,
/// it [keeps] that for the next request, by asking for a byte.
Future<HttpClientResponse> get(
  HttpClient http,
  Uri url,
  Map<String, String> headers,
  CancellationToken token, {
  bool followRedirects = true,
  bool keeps = false,
  Duration? timeout,
}) async {
  final opening = http.getUrl(url);
  final HttpClientRequest request;
  try {
    // Its own timeout is for connecting, a proxy's answer not included.
    request = await opening.timeout(timeout ?? silence * 2).asCancellable(token);
  } catch (e) {
    // Nobody's when it opens: it would keep its connection from the others.
    unawaited(opening.then(keeps && e is CancelledException ? (request) => _spend(request, headers) : _abort, onError: (_) {}));
    if (e is TimeoutException) closeIdle(http);
    rethrow;
  }
  headers.forEach(request.headers.set);
  request.followRedirects = followRedirects;
  final answer = request.close();
  try {
    return await answer.timeout(timeout ?? silence).asCancellable(token);
  } catch (e) {
    answer.ignore();
    _abort(request);
    if (e is TimeoutException) closeIdle(http);
    rethrow;
  }
}

void _spend(HttpClientRequest request, Map<String, String> headers) {
  headers.forEach(request.headers.set);
  request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-0');
  request.close().then((response) => response.drain<void>()).timeout(silence, onTimeout: request.abort).ignore();
}

void _abort(HttpClientRequest request) {
  request.done.ignore();
  request.abort();
}

/// What [response] brings, until it brings nothing for [silence].
Stream<List<int>> audible(HttpClient http, HttpClientResponse response) => response.timeout(silence, onTimeout: (sink) {
  closeIdle(http);
  sink
    ..addError(TimeoutException('The server went silent', silence))
    ..close();
});
