// Runs the app under a UI test, headless (flutter_tester: no window, no app)
// and alone on this machine: its library, settings and token in a temporary
// directory, Listenjar's API a mock (mock_backend.dart), a podcast served
// from here (podcast_host.dart), YouTube's search too (youtube_host.dart), no other host reachable, and audio that
// plays to nobody (silent_player.dart). Everything else is the app's own,
// SQLite included.
//
// Waits are for what they wait for, never for a time. One uiTest a file.
import 'dart:io';
import 'dart:ui' show AppLifecycleState, ViewFocusDirection, ViewFocusEvent, ViewFocusState;

import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:audio_service_platform_interface/no_op_audio_service.dart';
import 'package:desktop/config.dart';
import 'package:desktop/main.dart' as app;
import 'package:desktop/shared_links.dart' show IncomingLinks;
import 'package:desktop/youtube.dart' show YouTubeService;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show databaseFactory, databaseFactoryFfiNoIsolate;

import 'mock_backend.dart';
import 'podcast_host.dart';
import 'silent_player.dart';
import 'youtube_host.dart';

export 'package:desktop/backend/models.dart' show Feed, Plan;
export 'package:flutter/services.dart' show LogicalKeyboardKey;
export 'package:flutter_test/flutter_test.dart';

/// A test of the Mac app in a wide window in front, signed out, with nothing
/// in its library; [before] it starts, the backend can be given accounts.
void uiTest(String description, Future<void> Function(Ui ui) body, {void Function(MockBackend backend)? before}) {
  // Live: its servers, files and SQLite are real, so its time is too.
  final binding = LiveTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  setUpAll(_fonts);
  testWidgets(
    description,
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(1200, 800);
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      final home = await Directory.systemTemp.createTemp('listenjar-ui-test');
      PathProviderPlatform.instance = _Paths(home.path);
      // audio_service's cache of artwork.
      databaseFactory = databaseFactoryFfiNoIsolate;
      await databaseFactory.setDatabasesPath('${home.path}/databases');
      AudioServicePlatform.instance = NoOpAudioService();
      JustAudioPlatform.instance = SilentAudio();
      final backend = await MockBackend.start();
      final podcast = await PodcastHost.start();
      final youtube = await YouTubeHost.start();
      before?.call(backend);
      HttpOverrides.global = _Network(backend, youtube);

      final services = await app.startServices(YouTubeService());
      final ui = Ui._(tester, services, backend, podcast, youtube);
      await tester.pumpWidget(app.App(services: services, links: IncomingLinks(const [])));
      binding
        ..handleAppLifecycleStateChanged(AppLifecycleState.resumed)
        ..handleViewFocusChanged(
          ViewFocusEvent(viewId: tester.view.viewId, state: ViewFocusState.focused, direction: ViewFocusDirection.undefined),
        );
      await ui.until('the account', () => !services.account.restoring);
      await body(ui);
      expect(backend.unknown, isEmpty, reason: 'operations mock_backend.dart doesn’t have');

      await services.player.stop();
      await tester.pumpWidget(const SizedBox());
      await podcast.close();
      await youtube.close();
      await backend.close();
      await home.delete(recursive: true);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    timeout: const Timeout(Duration(minutes: 1)),
  );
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
  Ui._(this.tester, this.services, this.backend, this.podcast, this.youtube);
  final WidgetTester tester;
  final app.AppServices services;
  final MockBackend backend;
  final PodcastHost podcast;
  final YouTubeHost youtube;

  /// Pumps until [done], at most half a minute.
  Future<void> until(String what, bool Function() done) async {
    final waited = Stopwatch()..start();
    while (!done()) {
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

  /// Scrolls to [target] and clicks it, and waits for what it opens.
  Future<void> click(FinderBase<Element> target) async {
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await _still();
  }

  /// Presses [key], with Option held if [alt], and waits for what it opens.
  Future<void> press(LogicalKeyboardKey key, {bool alt = false}) async {
    if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(key);
    if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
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

/// The app's API is [backend], YouTube is [youtube], other servers on this machine are themselves,
/// and the rest of the internet can't be reached.
final class _Network extends HttpOverrides {
  _Network(this.backend, this.youtube);
  final MockBackend backend;
  final YouTubeHost youtube;

  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..connectionFactory = (url, _, _) {
      // TLS is the factory's to do, so YouTube's host goes without.
      if (url.host == 'www.youtube.com') return Socket.startConnect(InternetAddress.loopbackIPv4, youtube.port);
      if (url.host != 'localhost' && url.host != '127.0.0.1') throw SocketException('${url.host} is off in UI tests');
      return Socket.startConnect(InternetAddress.loopbackIPv4, url.port == devConfig.api.port ? backend.port : url.port);
    };
}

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
}
