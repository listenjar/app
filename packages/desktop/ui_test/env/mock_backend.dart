// Listenjar's backend for UI tests: the operations of public.yaml the tests
// use, answered from memory in the models generated from it (lib/backend),
// so an answer that isn't in the contract doesn't compile. An operation it
// doesn't have answers 501 and fails the run (main.dart): add it here.
//
// Its accounts are made by the tests ([accountsPath]), each its own.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:desktop/backend/models.dart';

import 'serve.dart';

/// Where tests make accounts (harness.dart): a [TestAccount], answered 409
/// when its email is taken, since no two tests share an account.
const accountsPath = '/test/accounts';

/// Where tests read, at `/<email>`, the installs an account's calls came from.
const installsPath = '/test/installs';

/// Where audio is uploaded, and tests read it, under its episode's id.
const uploadsPath = '/test/uploads';

typedef TestAccount = ({User user, String password, List<Feed> feeds});

Map<String, Object?> encodeAccount(TestAccount account) => {
  'user': account.user.toJson(),
  'password': account.password,
  'feeds': [for (final f in account.feeds) f.toJson()],
};

TestAccount _decodeAccount(Object? json) {
  final {'user': user, 'password': password as String, 'feeds': feeds as List<Object?>} = json as Map<String, Object?>;
  return (user: User.fromJson(user), password: password, feeds: [for (final f in feeds) Feed.fromJson(f)]);
}

Future<HttpServer> serveBackend(List<String> unknown) {
  /// By email.
  final accounts = <String, TestAccount>{};

  /// Whose each token is, by email.
  final sessions = <String, String>{};
  var signedIn = 0;

  /// Each feed's, by the feed's id and the episode's.
  final episodes = <String, Map<String, Episode>>{};

  /// What each listener's devices told of their library, by email, oldest
  /// first: a [Follow] or an [EpisodeState], and the token that told it.
  final libraries = <String, List<(String, PublicJsonValue)>>{};

  /// The installs each account's calls came from, by email.
  final installs = <String, Set<String>>{};

  /// What was uploaded, by its episode's id.
  final uploads = <String, ({String contentType, Uint8List bytes})>{};

  return serve('backend', unknown, (request) async {
    final path = request.uri.path;
    if (request.uri.pathSegments case ['test', 'uploads', final id]) {
      if (request.method == 'PUT') {
        final bytes = await request.fold(BytesBuilder(copy: false), (all, chunk) => all..add(chunk));
        if (uploads.containsKey(id)) return status(request, HttpStatus.preconditionFailed);
        uploads[id] = (contentType: '${request.headers.contentType}', bytes: bytes.takeBytes());
        return status(request, HttpStatus.ok);
      }
      final audio = uploads[id];
      if (audio == null) return status(request, HttpStatus.notFound);
      request.response
        ..headers.contentType = ContentType.parse(audio.contentType)
        ..add(audio.bytes);
      await request.response.close();
      return true;
    }
    if (request.uri.pathSegments case ['test', 'installs', final email]) return json(request, [...?installs[email]]);
    final body = await utf8.decodeStream(request);

    if (request.method == 'POST' && path == accountsPath) {
      final made = _decodeAccount(jsonDecode(body));
      if (accounts.containsKey(made.user.email)) return status(request, HttpStatus.conflict);
      accounts[made.user.email] = made;
      return status(request, HttpStatus.noContent);
    }
    if (request.method == 'POST' && path == '/desktop/password') {
      final asked = PasswordSignIn.fromJson(jsonDecode(body));
      final known = accounts[asked.email];
      if (known == null || known.password != asked.password) return status(request, HttpStatus.unauthorized);
      final session = Session(token: 'token-${++signedIn}', user: known.user);
      sessions[session.token] = asked.email;
      return json(request, session.toJson());
    }
    if (request.method == 'POST' && path == '/desktop/google') {
      final known = accounts[GoogleSignIn.fromJson(jsonDecode(body)).code];
      if (known == null) return status(request, HttpStatus.badRequest);
      final session = Session(token: 'token-${++signedIn}', user: known.user);
      sessions[session.token] = known.user.email;
      return json(request, session.toJson());
    }

    final token = request.headers.value(HttpHeaders.authorizationHeader)?.replaceFirst('Bearer ', '');
    final account = accounts[sessions[token]];
    if ((account, request.headers.value('x-install')) case (final account?, final install?)) {
      (installs[account.user.email] ??= {}).add(install);
    }
    final feed = switch (request.uri.pathSegments) {
      ['me', 'feeds', final id, ...] => account?.feeds.where((f) => f.id == id).firstOrNull,
      _ => null,
    };
    final episode = switch (request.uri.pathSegments) {
      ['me', 'feeds', _, 'episodes', final id, ...] => episodes[feed?.id]?[id],
      _ => null,
    };
    final operation = switch ((request.method, request.uri.pathSegments)) {
      (final method, ['me', 'feeds', _, 'episodes', _, ...final rest]) =>
        '$method /me/feeds/{feedId}/episodes/{episodeId}${rest.map((s) => '/$s').join()}',
      (final method, ['me', 'feeds', != 'checked', ...final rest]) => '$method /me/feeds/{feedId}${rest.map((s) => '/$s').join()}',
      (final method, _) => '$method $path',
    };
    switch (operation) {
      case 'GET /me' ||
          'POST /logout' ||
          'POST /me/sync' ||
          'POST /me/feeds/checked' ||
          'GET /me/feeds/{feedId}/episodes' ||
          'POST /me/feeds/{feedId}/episodes' ||
          'POST /me/feeds/{feedId}/episodes/{episodeId}/upload' ||
          'POST /me/feeds/{feedId}/episodes/{episodeId}/complete' when account == null:
        return status(request, HttpStatus.unauthorized);
      case 'GET /desktop/google/url':
        final {'redirectUri': back, 'state': state} = request.uri.queryParameters;
        return json(request, AuthUrl(url: _google(back, state)).toJson());
      case 'GET /me':
        return json(request, account!.user.toJson());
      case 'POST /logout':
        sessions.remove(token);
        return status(request, HttpStatus.noContent);
      // Tells each device what the others told; which change is newer, only
      // the real backend says.
      case 'POST /me/sync':
        final asked = SyncRequest.fromJson(jsonDecode(body));
        final told = <PublicJsonValue>[...?asked.follows, ...?asked.episodes];
        // Without the Cloud a library stays on its device.
        if (account!.user.storageLimitBytes == null && told.isNotEmpty) return false;
        final library = libraries[account.user.email] ??= [];
        final others = [for (final (by, change) in library.skip(asked.since)) if (by != token) change];
        library.addAll([for (final change in told) (token!, change)]);
        return json(request, SyncResponse(
          user: account.user,
          feeds: account.feeds,
          follows: [...others.whereType<Follow>()],
          episodes: [...others.whereType<EpisodeState>()],
          version: library.length,
          more: false,
        ).toJson());
      case 'POST /me/feeds/checked':
        CheckedFeeds.fromJson(jsonDecode(body));
        return json(request, [for (final f in account!.feeds) f.toJson()]);
      case 'GET /me/feeds/{feedId}/episodes' || 'POST /me/feeds/{feedId}/episodes' when feed == null:
      case 'POST /me/feeds/{feedId}/episodes/{episodeId}/upload' ||
              'POST /me/feeds/{feedId}/episodes/{episodeId}/complete'
          when episode == null:
        return status(request, HttpStatus.notFound);
      case 'GET /me/feeds/{feedId}/episodes':
        return json(request, [for (final e in episodes[feed!.id]?.values ?? const <Episode>[]) e.toJson()]);
      case 'POST /me/feeds/{feedId}/episodes':
        final asked = NewEpisode.fromJson(jsonDecode(body));
        final made = episodes[feed!.id] ??= {};
        final had = made.values.where((e) => e.sourceUrl == asked.sourceUrl).firstOrNull;
        final now = had ?? Episode(
          id: '${feed.id}-${made.length + 1}',
          createdAt: asked.publishedAt,
          publishedAt: asked.publishedAt,
          sourceUrl: asked.sourceUrl,
          title: asked.title,
          durationSeconds: asked.durationSeconds,
          number: asked.number,
        );
        made[now.id] = now;
        request.response.statusCode = had == null ? HttpStatus.created : HttpStatus.ok;
        return json(request, now.toJson());
      case 'POST /me/feeds/{feedId}/episodes/{episodeId}/upload':
        final asked = NewUpload.fromJson(jsonDecode(body));
        request.response.statusCode = HttpStatus.created;
        return json(request, PresignedUpload(
          expiresAt: '2099-01-01T00:00:00Z',
          headers: {'Content-Type': asked.contentType.value, 'If-None-Match': '*'},
          method: PresignedUploadMethod.pUT,
          url: '${Uri.http('127.0.0.1:${request.connectionInfo!.localPort}', '$uploadsPath/${episode!.id}')}',
        ).toJson());
      case 'POST /me/feeds/{feedId}/episodes/{episodeId}/complete' when !uploads.containsKey(episode!.id):
        return status(request, HttpStatus.badRequest);
      case 'POST /me/feeds/{feedId}/episodes/{episodeId}/complete':
        final audio = uploads[episode!.id]!;
        final live = Episode.fromJson({
          ...episode.toJson(),
          'contentType': audio.contentType,
          'byteLength': audio.bytes.length,
          'uploadedAt': '2026-11-29T00:00:00Z',
        });
        episodes[feed!.id]![live.id] = live;
        return json(request, live.toJson());
      default:
        return false;
    }
  });
}

/// Google's page for [redirectUri]: where Google goes back to, but for the
/// `code`, which is the email of the account to sign in to.
String _google(String redirectUri, String state) =>
    '${Uri.parse(redirectUri).replace(queryParameters: {'state': state})}';
