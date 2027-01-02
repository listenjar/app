// Runs the app under a UI test, headless (flutter_tester: no window, no app)
// in the test env (e2eenv in the listenjar monorepo; env/): its library,
// settings and token in a temporary directory, Listenjar's API the real
// backend on a database of the test's own (env/backend.dart), YouTube and the
// podcast's host the env's mocks, no other host reachable, audio that plays
// to nobody
// (silent_player.dart) and video that draws nothing (silent_picture.dart). Everything else is the app's own, SQLite included.
//
// Waits are for what they wait for, never for a time. One uiTest a file.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'dart:ui' show AppLifecycleState, PointerDeviceKind, ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:audio_service_platform_interface/no_op_audio_service.dart';
import 'package:desktop/analytics.dart' show Analytics;
import 'package:desktop/backend/models.dart'
    show EpisodeState, Feed, Follow, NewEpisode, Passkey, PasswordSignIn, Plan, PublicJsonValue, Session, SyncRequest, SyncResponse, User;
import 'package:desktop/config.dart';
import 'package:desktop/main.dart' as app;
import 'package:desktop/player.dart' show Player;
import 'package:desktop/settings_page.dart' show AccountCard, SettingsPage, SettingsPane;
import 'package:desktop/shared_links.dart' show IncomingLinks;
import 'package:desktop/signin.dart' show apiClient, loadToken;
import 'package:desktop/sync.dart' show episodeIdOf;
import 'package:desktop/watch.dart' show Watch;
import 'package:desktop/youtube.dart' show YouTubeService;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactory, databaseFactoryFfiNoIsolate;

import '../env/addresses.dart' as env;
import '../env/backend.dart';
import '../env/duckfunnel.dart';
import '../env/podcasts.dart';
import 'silent_picture.dart';
import 'silent_player.dart';

export 'package:desktop/backend/models.dart' show EpisodeState, Feed, FeedVisibility, Follow, NewEpisode, Passkey, Plan, Source, SourceKind, SyncResponse;
// A YouTube feed's id is its source's, as an episode's is.
export 'package:desktop/sync.dart' show episodeIdOf;
export 'package:flutter/services.dart' show LogicalKeyboardKey;
export 'package:flutter_test/flutter_test.dart';

/// A test of the Mac app in a window of [size] in front, a wide one unless
/// told, signed out, with nothing in its library; [before] it starts, the
/// backend can be given accounts. Its use isn't counted, unless it's
/// [counted], as a client no other test may be, which asks first if so, by
/// [clock] if given: its time, and how often it counts again whoever still
/// uses the app.
void uiTest(
  String description,
  Future<void> Function(Ui ui) body, {
  Future<void> Function(Backend backend)? before,
  ({String client, bool asks})? counted,
  ({DateTime Function() now, Duration every})? clock,
  Size size = const Size(1200, 800),
}) {
  // Live: its servers, files and SQLite are real, so its time is too.
  final binding = LiveTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  setUpAll(_fonts);
  testWidgets(
    description,
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(() => binding.setSurfaceSize(null));
      await _window(tester, size);
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      final home = await env.home.createTemp();
      PathProviderPlatform.instance = _Paths(home.path);
      // audio_service's cache of artwork.
      databaseFactory = databaseFactoryFfiNoIsolate;
      await databaseFactory.setDatabasesPath('${home.path}/databases');
      AudioServicePlatform.instance = NoOpAudioService();
      Player.makeSound = SilentSound.new;
      Watch.makePicture = SilentPicture.new;
      MediaNetwork.reset();
      HttpOverrides.global = _Network();
      final backend = await Backend._start();
      addTearDown(backend._stop);
      await before?.call(backend);

      final services = await app.startServices(
        YouTubeService(),
        analytics: counted == null ? null : Analytics(
          (url: env.Address.duckfunnel.url, id: counted.client, secret: 'secret'),
          asks: counted.asks,
          clock: clock?.now ?? DateTime.now,
          every: clock?.every ?? const Duration(minutes: 1),
        ),
      );
      final ui = Ui._(tester, services, backend);
      final warnings = Logger.root.onRecord.where((r) => r.level >= Level.WARNING).listen((r) => ui._warnings.add('${r.message} ${r.error ?? ''}'));
      addTearDown(warnings.cancel);
      await tester.pumpWidget(app.App(services: services, links: IncomingLinks(const [])));
      binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed)
        ..handleViewFocusChanged(
          ViewFocusEvent(viewId: tester.view.viewId, state: ViewFocusState.focused, direction: ViewFocusDirection.undefined),
        );
      await ui.until('the account', () => !services.account.restoring);
      await body(ui);

      await services.player.stop();
      await tester.pumpWidget(const SizedBox());
      // `home` stays: the app may still be keeping something in it (the
      // listener as the API last said, unawaited), and a write into a
      // directory deleted under it fails the test. The env deletes them all.
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    // Each test starts a backend of its own, and the heaviest (a Cloud's
    // uploads, a YouTube video's download) take over a minute side by side
    // with the rest on a busy machine. Each wait has its own limit (until).
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

/// Makes the window [size], what the app is laid out in and what it's told of
/// it alike: the live binding lays it out in a surface of its own, 800x600
/// unless set, whatever size the view says it is.
Future<void> _window(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  await tester.binding.setSurfaceSize(size);
}

/// Text as wide as letters are, not flutter_tester's squares: Flutter's own
/// Roboto, the same on every machine, in place of the system's font.
Future<void> _fonts() async {
  final fonts = Directory('${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts');
  final loader = FontLoader('.AppleSystemUIFont');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(File('${fonts.path}/Roboto-$weight.ttf').readAsBytes().then(ByteData.sublistView));
  }
  await loader.load();
}

/// The app under test.
final class Ui {
  Ui._(this.tester, this.services, this.backend);
  final WidgetTester tester;
  final app.AppServices services;
  final Backend backend;
  final podcast = const Podcasts();
  final youtube = const YouTube();

  /// Pumps until [done], at most half a minute.
  Future<void> until(String what, bool Function() done) async {
    final waited = Stopwatch()..start();
    while (!done()) {
      if (waited.elapsed > const Duration(seconds: 30)) fail('Waited too long for $what. $_meanwhile');
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// What the app warned of in its log since the test began.
  final _warnings = <String>[];

  /// For a wait that failed: what was there instead, and what went wrong.
  String get _meanwhile {
    final texts = tester.widgetList<Text>(find.byType(Text).hitTestable());
    return [
      'On screen: ${texts.map((text) => text.data ?? text.textSpan?.toPlainText() ?? '').join(' | ')}',
      if (_warnings.isNotEmpty) 'The app warned: ${_warnings.join('; ')}',
    ].join('\n');
  }

  /// Asks [ask] until what it answers is [enough], at most half a minute.
  Future<T> heard<T>(String what, Future<T> Function() ask, bool Function(T) enough) async {
    final waited = Stopwatch()..start();
    while (true) {
      final answer = await ask();
      if (enough(answer)) return answer;
      if (waited.elapsed > const Duration(seconds: 30)) fail('Waited too long for $what');
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  /// Clicks [label] in the sidebar, and waits for the page it opens to be
  /// the one in front.
  Future<void> sidebar(String label) async {
    final row = find.ancestor(of: find.text(label), matching: find.byWidgetPredicate((w) => '${w.runtimeType}' == '_RailItem'));
    await tester.tap(row);
    await _still();
  }

  /// Opens Settings from the sidebar, then [pane]'s page from its first, or
  /// from the page it's opened from.
  Future<void> settings(SettingsPane pane) async {
    if (pane.over case final over?) {
      await settings(over);
      await until('the way to ${pane.title}', () => find.text(pane.title).evaluate().isNotEmpty);
      return click(find.text(pane.title));
    }
    await sidebar('Settings');
    // Settings opens as it was left; a second tap goes back to its first page.
    if (find.byType(SettingsPage).evaluate().isEmpty) await sidebar('Settings');
    await click(switch (pane) {
      SettingsPane.account => find.byType(AccountCard),
      _ => find.descendant(of: find.byType(SettingsPage), matching: find.text(pane.title)),
    });
  }

  /// Opens Now Playing from the mini player.
  Future<void> nowPlaying() async {
    final open = find.byTooltip('Now Playing').hitTestable();
    await until('the mini player', () => open.evaluate().isNotEmpty);
    await tester.tap(open);
    await _still();
  }

  /// Scrolls to [target] and clicks it, and waits for what it opens.
  Future<void> click(FinderBase<Element> target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await _still();
  }

  /// Holds [target] down, as a long press does, and waits for what it opens.
  Future<void> hold(FinderBase<Element> target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.longPress(target);
    await _still();
  }

  /// Double-clicks [at] with a mouse, and waits for what it opens. Both clicks
  /// land before the next frame: on a busy machine one frame between them can
  /// take longer than a double-click may.
  Future<void> doubleClick(Offset at) async {
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await _still();
  }

  /// Resizes the window to [size], as a listener drags its corner or turns
  /// their phone, and waits for the app to be laid out in it.
  Future<void> window(Size size) async {
    await _window(tester, size);
    await _still();
  }

  /// Presses [key], with Option held if [alt], and waits for what it opens.
  Future<void> press(LogicalKeyboardKey key, {bool alt = false}) async {
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(key);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await _still();
  }

  /// Puts another app in front of the window, and does [meanwhile]; unless
  /// [back], Flutter doesn't hear that the window is in front again.
  Future<void> away(void Function() meanwhile, {bool back = true}) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    meanwhile();
    await _still();
    if (back) await this.back();
  }

  /// Puts an SD card in the phone, or takes it out, while another app is in
  /// front, as a listener would; what's on it stays. Returns the app's folder
  /// on it.
  Future<Directory> card({required bool inside}) async {
    final paths = PathProviderPlatform.instance as _Paths;
    await away(() => paths.card = inside);
    return Directory('${paths.root}/card');
  }

  /// The app's session ends on the server, as when it expires or the
  /// listener signs out everywhere, and the app hears so: signed out, by no
  /// doing of theirs here.
  Future<void> sessionEnds() async {
    final token = await loadToken();
    if (token == null) throw StateError('Signed out already');
    final client = HttpClient();
    try {
      final request = await client.postUrl(devConfig.api.resolve('/logout'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != HttpStatus.noContent) throw StateError('POST /logout ${response.statusCode}');
    } finally {
      client.close(force: true);
    }
    // Asked again while one asking is under way: that one may have begun
    // before.
    await until('signed out', () {
      unawaited(services.account.refresh(force: true));
      return services.account.user == null;
    });
  }

  /// Tells Flutter that the window is in front.
  Future<void> back() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await _still();
  }

  /// Waits for every route to arrive, or leave.
  Future<void> _still() async {
    await tester.pump();
    await tester.pump();
    await until('the pages to be still', () => find.byType(Navigator, skipOffstage: false).evaluate().every((e) {
      var moving = false;
      ((e as StatefulElement).state as NavigatorState).popUntil((route) {
        final status = route is ModalRoute ? route.animation?.status : null;
        moving = status == AnimationStatus.forward || status == AnimationStatus.reverse;
        return true;
      });
      return !moving;
    }));
  }
}

/// Listenjar's backend, the test's own: the real one, with a database
/// nothing else is in, until the test ends (env/backend.dart).
final class Backend {
  Backend._(this.port, this._release);

  /// Where it listens on this machine, in place of the app's API
  /// ([localPort]).
  final int port;
  final void Function() _release;

  /// The one the test under way runs against.
  static Backend? current;

  /// Asks the env for a backend, and holds the request that keeps it.
  static Future<Backend> _start() async {
    final client = HttpClient();
    final request = await client.postUrl(env.Address.control.url.resolve(backendsPath));
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok) throw StateError('The env started no backend: ${response.statusCode} ${await utf8.decodeStream(response)}');
    final said = Completer<String>();
    final held = response.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (line) {
        if (!said.isCompleted) said.complete(line);
      },
      onError: (Object error) {
        if (!said.isCompleted) said.completeError(error);
      },
      onDone: () {
        if (!said.isCompleted) said.completeError(StateError('The env started no backend: ${response.statusCode}'));
      },
    );
    final {'port': port as int} = jsonDecode(await said.future) as Map<String, Object?>;
    return current = Backend._(port, () {
      unawaited(held.cancel());
      client.close(force: true);
    });
  }

  void _stop() {
    if (current == this) current = null;
    _release();
  }

  Uri _control(String path, [Map<String, String>? query]) =>
    env.Address.control.url.resolve(path).replace(queryParameters: query);

  /// Makes an account that signs in with [password], or without one has
  /// only its [passkeys], on a [plan] with [storageLimitBytes] of Cloud
  /// storage if any, and its [feeds] in the Cloud. A feed of a YouTube source
  /// has its source's id ([episodeIdOf] its URL), as the backend names it; a
  /// podcast of the listener's own gets an id there, whatever it was given.
  Future<User> account({
    required String email,
    required String password,
    Plan plan = Plan.free,
    int? storageLimitBytes,
    List<Feed> feeds = const [],
    List<Passkey> passkeys = const [],
  }) async {
    final made = decodeAccount(await _send('POST', _control(accountsPath(port)), jsonEncode(encodeAccount((
      email: email,
      password: password.isEmpty ? null : password,
      plan: plan,
      storageLimitBytes: storageLimitBytes,
      feeds: feeds,
      passkeys: passkeys,
    )))));
    for (final (i, feed) in feeds.indexed) {
      if (feed.source != null && made.feeds[i].id != feed.id) {
        throw StateError('The feed of ${feed.source!.url} is ${made.feeds[i].id}, its source’s id, not ${feed.id}');
      }
    }
    return User(id: made.userId, email: email, name: '', plan: plan, storageLimitBytes: storageLimitBytes);
  }

  /// The installs the calls of [email]'s account came from, as the backend
  /// told Listenjar's duckfunnel.
  Future<List<Object?>> installs(String email) async =>
    (await _send('GET', _control(installsPath(port), {'email': email})))! as List<Object?>;

  /// The addresses the server may wake [email]'s iPhones at.
  Future<List<Object?>> pushes(String email) async => [
    for (final device in (await _send('GET', _control(pushesPath(port), {'email': email})))! as List<Object?>)
      (device! as Map<String, Object?>)['token'],
  ];

  /// Another device of the listener's, signed in.
  Future<Device> device({required String email, required String password}) async {
    final session = await _post('/desktop/password', PasswordSignIn(email: email, password: password));
    return Device._(Session.fromJson(session).token);
  }

  /// Another listener's device uploads [audio] of the video at [sourceUrl]
  /// to the bucket, unless audio landed there already: whoever uploads next
  /// finds it there first.
  Future<void> land(String sourceUrl, Uint8List audio) =>
    _send('PUT', _control(audioPath(port), {'sourceUrl': sourceUrl}), audio, ContentType('audio', 'mp4'));

  /// The audio uploaded of the video at [sourceUrl]; null until there is.
  Future<Uint8List?> audio(String sourceUrl) async {
    final {'url': url as String?} = (await _send('GET', _control(audioPath(port), {'sourceUrl': sourceUrl})))! as Map<String, Object?>;
    if (url == null) return null;
    final client = HttpClient();
    try {
      final response = await (await client.getUrl(Uri.parse(url))).close();
      final bytes = await response.fold(BytesBuilder(copy: false), (all, chunk) => all..add(chunk));
      return response.statusCode == HttpStatus.ok ? bytes.takeBytes() : null;
    } finally {
      client.close(force: true);
    }
  }
}

/// Asks the env's controls: what they answer, decoded.
Future<Object?> _send(String method, Uri url, [Object? body, ContentType? type]) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, url);
    if (type != null) request.headers.contentType = type;
    switch (body) {
      case final String text:
        request.write(text);
      case final List<int> bytes:
        request.add(bytes);
    }
    final response = await request.close();
    final said = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.ok) throw StateError('$method $url ${response.statusCode}: $said');
    return jsonDecode(said);
  } finally {
    client.close(force: true);
  }
}

/// The email of a Google account as the env's Google makes them
/// (google-oauth-mock): each time its page is opened, a person nobody was
/// before.
final googleEmail = RegExp(r'^person-[a-z0-9]+@example\.com$');

/// Another device of the listener's, as Listenjar's backend knows it.
final class Device {
  Device._(this._token);
  final String _token;
  var _since = 0;

  /// Tells what changed on it, and hears what changed on the others since it
  /// last did.
  Future<SyncResponse> sync({List<Follow> follows = const [], List<EpisodeState> episodes = const []}) async {
    final body = SyncRequest(since: _since, follows: follows, episodes: episodes);
    final answer = SyncResponse.fromJson(await _post('/me/sync', body, token: _token));
    _since = answer.version;
    return answer;
  }

  /// Uploads [episode] to the feed [id], in the listener's Cloud, its audio
  /// having landed ([Backend.land]).
  Future<void> upload(String id, NewEpisode episode) async {
    final client = http.Client();
    try {
      final api = apiClient(devConfig.api, client, () => _token);
      final made = await api.createEpisode(feedId: id, body: episode);
      await api.completeEpisode(feedId: id, episodeId: made.id);
    } finally {
      client.close();
    }
  }

  /// Removes the feed [id] from the listener's Cloud, RSS and all.
  Future<void> removeFeed(String id) async {
    final client = HttpClient();
    try {
      final request = await client.deleteUrl(devConfig.api.resolve('/me/feeds/$id'));
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      final response = await request.close();
      await response.drain<void>();
      if (response.statusCode != HttpStatus.noContent) throw StateError('DELETE /me/feeds/$id ${response.statusCode}');
    } finally {
      client.close(force: true);
    }
  }
}

Future<Object?> _post(String path, PublicJsonValue body, {String? token}) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(devConfig.api.resolve(path));
    if (token != null) request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.write(jsonEncode(body.toJson()));
    final response = await request.close();
    final said = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.ok) throw StateError('$path ${response.statusCode}: $said');
    return jsonDecode(said);
  } finally {
    client.close(force: true);
  }
}

/// What [client] told the duckfunnel every test in the run shares.
Future<Told> told(String client) async =>
  decodeTold(await _get(env.Address.duckfunnel.url.resolve('$toldPath/$client')));

/// Sets the clock duckfunnel has for [client] to [now], from which it runs on.
Future<void> duckfunnelClock(String client, DateTime now) =>
  _put(env.Address.duckfunnel.url.resolve('$clockPath/$client'), {'now': now.toUtc().toIso8601String()});

/// Has duckfunnel refuse [client]'s events with these [names], as it refuses
/// one a client may not send.
Future<void> refuseEvents(String client, List<String> names) =>
  _put(env.Address.duckfunnel.url.resolve('$refusePath/$client'), {'names': names});

Future<void> _put(Uri url, Object body) async {
  final client = HttpClient();
  try {
    final request = await client.putUrl(url);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
    final response = await request.close();
    final said = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.noContent) throw StateError('PUT $url ${response.statusCode}: $said');
  } finally {
    client.close(force: true);
  }
}

Future<Object?> _get(Uri url) async {
  final client = HttpClient();
  try {
    final response = await (await client.getUrl(url)).close();
    return jsonDecode(await utf8.decodeStream(response));
  } finally {
    client.close(force: true);
  }
}

/// YouTube, which every test in the run shares: youtube-web-mock, through
/// its test controls.
final class YouTube {
  const YouTube();

  /// Makes a playlist of [videos], whose [id] (PL…) no other test may have.
  /// [audio], one of youtube-web-mock's audioFixtures, is all the media they have.
  Future<void> playlist(String id, List<({String id, String title})> videos, {String? audio}) => listing(
    id,
    [for (final v in videos) {'id': v.id, 'title': v.title, 'media_fixture': ?audio}],
  );

  /// Makes a playlist of [videos], each as youtube-web-mock's PlaylistVideo,
  /// [owner]'s. Their pages say the same, but the [failPage]th, which YouTube
  /// answers with a 503. [sort] names the order they're in, as the sort menu
  /// over a podcast's playlist does; other playlists have no menu.
  Future<void> listing(
    String id,
    List<Map<String, Object?>> videos, {
    List<List<Map<String, Object?>>>? more,
    String? title,
    ({String id, String name})? owner,
    ({String id, String name})? artist,
    int? failPage,
    String? sort,
  }) =>
      _control(env.Address.youtube.url.resolve('/__mock__/playlist'), {
        'id': id,
        'title': ?title,
        'owner': ?_owner(owner),
        'artist': ?_owner(artist),
        'pages': [videos, ...?more],
        'fail_page': ?failPage,
        'sort': ?sort,
      });

  /// Makes a channel's page with [tabs], by the slugs YouTube's links end in.
  /// No other test may have its [id], or its [handle].
  Future<void> channel(
    String id, {
    required String handle,
    required String name,
    required List<String> tabs,
    List<({String id, String title, bool podcast})> playlists = const [],
    List<({String id, String title})> releases = const [],
    List<({String id, String title})> shorts = const [],
  }) => _control(env.Address.youtube.url.resolve('/__mock__/channel'), {
    'id': id,
    'handle': handle,
    'name': name,
    'tabs': tabs,
    'playlists': [
      for (final p in playlists) {'id': p.id, 'title': p.title, 'podcast': p.podcast, 'count': '2 videos'},
      for (final p in releases) {'id': p.id, 'title': p.title, 'release': true, 'count': '2 videos'},
    ],
    'shorts': [for (final v in shorts) {'id': v.id, 'title': v.title}],
  });

  static Map<String, Object?>? _owner(({String id, String name})? owner) => owner == null ? null : {'id': owner.id, 'name': owner.name};

  /// Makes [query] find [videos], or fail when they are null. No other test
  /// may search for it; a search nobody made fails too.
  Future<void> search(String query, List<({String id, String title, String channel, String length})>? videos) =>
      _control(env.Address.youtube.url.resolve('/__mock__/search'), {
        'query': query,
        'videos': [
          for (final v in videos ?? const [])
            {'id': v.id, 'title': v.title, 'channel': v.channel, 'length': v.length},
        ],
        if (videos == null) 'status': HttpStatus.internalServerError,
      });

  /// Holds or releases mock YouTube responses for [context] (`<playlist>:<page>`,
  /// `<videoId>`, `<channelId>`, `<channelId>:<tab>`).
  Future<void> gate(String context, {required bool enabled}) =>
      _control(env.Address.youtube.url.resolve('/__mock__/gate'), {'context': context, 'enabled': enabled});

  /// Signs the account whose SAPISID cookie is [sapisid], as a video's
  /// `cookie_session` has it, out of YouTube everywhere, or back in.
  Future<void> account(String sapisid, {required bool signedOut}) =>
      _control(env.Address.youtube.url.resolve('/__mock__/account'), {'sapisid': sapisid, 'signed_out': signedOut});

  /// Requests the mock has recorded for [context] so far.
  Future<List<Map<String, Object?>>> requests(String context) async {
    final client = HttpClient();
    try {
      final url = env.Address.youtube.url.resolve('/__mock__/requests').replace(queryParameters: {'context': context});
      final response = await (await client.getUrl(url)).close();
      final said = await utf8.decodeStream(response);
      if (response.statusCode != HttpStatus.ok) throw StateError('$url ${response.statusCode}: $said');
      return ((jsonDecode(said) as Map)['requests'] as List? ?? const []).cast<Map<String, Object?>>();
    } finally {
      client.close(force: true);
    }
  }
}

Future<void> _control(Uri url, Object? body) async {
  final client = HttpClient();
  try {
    final request = await client.postUrl(url);
    request.write(jsonEncode(body));
    final response = await request.close();
    final said = await utf8.decodeStream(response);
    if (response.statusCode != HttpStatus.noContent) throw StateError('$url ${response.statusCode}: $said');
  } finally {
    client.close(force: true);
  }
}

/// The system, as the Mac's runner answers for it over the notifications
/// channel (Notifications.swift), until the test ends.
final class Notifier {
  Notifier(Ui ui) {
    const channel = MethodChannel('listenjar/notifications');
    final messenger = ui.tester.binding.defaultBinaryMessenger..setMockMethodCallHandler(channel, _answer);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  /// What it says of Listenjar: `unasked`, until it asks the listener.
  var access = 'unasked';

  /// What the listener answers.
  var saysYes = false;

  /// What the app asked of it, but for [shown], the notifications.
  final asked = <String>[];
  final shown = <({String title, String body, String link})>[];

  Future<Object?> _answer(MethodCall call) async {
    if (call.method != 'show') asked.add(call.method);
    switch (call.method) {
      case 'access':
        return access;
      case 'ask':
        if (access == 'unasked') access = saysYes ? 'on' : 'off';
        return access == 'on';
      case 'show':
        final {'title': title as String, 'body': body as String, 'link': link as String} = call.arguments as Map;
        shown.add((title: title, body: body, link: link));
    }
    return null;
  }
}

/// The podcast's host, which every test in the run shares.
final class Podcasts {
  const Podcasts();

  /// The title of the show at [feed].
  static const show = 'A quiet show';
  static const episode = episodeTitle;

  Uri get feed => feedOf(show);

  /// The feed of a show titled [title], whose page is [link], with as many
  /// [episodes], which have [video] and a [transcript] too, if so.
  Uri feedOf(String title, {String? link, bool video = false, bool transcript = false, int episodes = 1}) =>
    feedAt(env.Address.podcasts.port, title, link: link, video: video, transcript: transcript, episodes: episodes);

  /// Puts out the next episode of the show titled [title], which no other
  /// test may have, and answers with its title.
  Future<String> publish(String title) async {
    _published[title] = (_published[title] ?? 1) + 1;
    await publishAt(env.Address.podcasts.port, title);
    return publishedTitle(_published[title]!);
  }

  static final _published = <String, int>{};

  /// What to search Apple's directory for to find the show titled [title]
  /// and its episode; [gone], an episode its feed no longer has.
  String search(String title, {bool gone = false}) => searchFor(title, gone: gone);

  /// A link to the show titled [title] in Apple Podcasts, and with [episode]
  /// to its episode there, or with [gone] to one Apple doesn't have.
  Future<String> appleLink(String title, {bool episode = false, bool gone = false}) async {
    final said = await _get(env.Address.podcasts.url.resolve('/search').replace(queryParameters: {'term': searchFor(title)}));
    final {'results': results as List<Object?>} = said! as Map<String, Object?>;
    final {'collectionId': id as int} = results.single! as Map<String, Object?>;
    return 'https://podcasts.apple.com/us/podcast/id$id${gone ? '?i=1' : episode ? '?i=$id' : ''}';
  }

  /// The episode's audio.
  Uri get audio => audioAt(env.Address.podcasts.port);
}

/// The network between the app and YouTube.
abstract final class MediaNetwork {
  /// How many of the next connections to its media servers go through, before
  /// [resets] more are reset, and [silent] more never hear an answer.
  static int passes = 0;
  static int resets = 0;
  static int silent = 0;

  /// How many of the next connections that upload never hear an answer.
  static int silentUploads = 0;

  /// There's none.
  static bool gone = false;

  /// Apple's directory (`itunes.apple.com`) accepts connections and says nothing,
  /// or cannot be reached at all.
  static bool appleSilent = false;
  static bool appleGone = false;

  static void reset() {
    passes = 0;
    resets = 0;
    silent = 0;
    silentUploads = 0;
    gone = false;
    appleSilent = false;
    appleGone = false;
  }

  /// What takes connections and says nothing.
  static final _silence = ServerSocket.bind(InternetAddress.loopbackIPv4, 0)
    .then((server) => server..listen((socket) => socket.listen((_) {}, onError: (_) {})));
}

/// The app's API is the test's backend, YouTube the env's, other servers on
/// this machine are themselves, and the rest of the internet can't be reached.
final class _Network extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(SecurityContext(withTrustedRoots: false)..setTrustedCertificates(env.youtubeCa))
        ..findProxy = ((url) => _youtube.hasMatch(url.host) ? 'PROXY 127.0.0.1:${env.Address.youtube.port}' : 'DIRECT')
        ..connectionFactory = (url, _, proxyPort) async {
          if (MediaNetwork.gone && _youtube.hasMatch(url.host)) {
            throw SocketException('Network is unreachable', address: InternetAddress.loopbackIPv4, port: url.port);
          }
          if (url.host.endsWith('.googlevideo.com')) {
            if (MediaNetwork.passes > 0) {
              MediaNetwork.passes--;
            } else if (MediaNetwork.resets > 0) {
              MediaNetwork.resets--;
              throw SocketException('Connection reset by peer', address: InternetAddress.loopbackIPv4, port: url.port);
            } else if (MediaNetwork.silent > 0) {
              MediaNetwork.silent--;
              return Socket.startConnect(InternetAddress.loopbackIPv4, (await MediaNetwork._silence).port);
            }
          }
          if (MediaNetwork.silentUploads > 0 && url.queryParameters.containsKey('X-Amz-Signature')) {
            MediaNetwork.silentUploads--;
            return Socket.startConnect(InternetAddress.loopbackIPv4, (await MediaNetwork._silence).port);
          }
          if (url.host == 'itunes.apple.com') {
            if (MediaNetwork.appleGone) {
              throw SocketException('Apple directory is unreachable', address: InternetAddress.loopbackIPv4, port: url.port);
            }
            if (MediaNetwork.appleSilent) {
              return Socket.startConnect(InternetAddress.loopbackIPv4, (await MediaNetwork._silence).port);
            }
          }
          return Socket.startConnect(InternetAddress.loopbackIPv4, proxyPort ?? switch (url) {
          Uri(host: 'localhost' || '127.0.0.1', :final port) => localPort(port),
          // In the clear: what a connection factory makes isn't secured.
          Uri(host: 'itunes.apple.com') => env.Address.podcasts.port,
          Uri(:final host) => throw SocketException('$host is off in UI tests'),
          });
        };
}

/// The hosts the env's YouTube answers for.
final _youtube = RegExp(r'^((www|m|music|accounts)\.)?youtube\.com$|\.googlevideo\.com$');

/// Every directory the app keeps things in, under [root].
final class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  Future<String> _made(String name) async => (await Directory('$root/$name').create(recursive: true)).path;

  @override
  Future<String?> getApplicationSupportPath() => _made('support');
  @override
  Future<String?> getApplicationCachePath() => _made('cache');
  @override
  Future<String?> getApplicationDocumentsPath() => _made('documents');
  @override
  Future<String?> getTemporaryPath() => _made('tmp');

  /// Whether an SD card is in the phone ([Ui.card]).
  var card = false;

  /// As Android answers: the phone's shared storage, then a card that's in.
  @override
  Future<List<String>?> getExternalStoragePaths({StorageDirectory? type}) async =>
    [await _made('shared'), if (card) await _made('card')];
}
