// A phone puts the app to sleep and moves between networks: the sockets it
// listens on are taken, and its connections die without a word. YouTube's
// videos play on, or play when there's a network again.
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/library.dart' show PodcastEpisode;
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/net.dart' as net;
import 'package:desktop/youtube.dart' show SourceRef, SourceRefKind;

import 'harness/harness.dart';
import 'harness/silent_player.dart';
import 'harness/sockets.dart';

void main() => uiTest('YouTube plays after the app slept, and once the network is back', (ui) async {
  net.silence = const Duration(milliseconds: 500);
  final player = ui.services.player;

  Future<PodcastEpisode> video(String id) async {
    final token = CancellationToken();
    final link = parseYouTubeLink('https://www.youtube.com/watch?v=$id')!;
    // As Search does with a link.
    final found = await (await ui.services.youtube.session(token)).lookup(SourceRef(SourceRefKind.video, link.id, link.url), token);
    final episode = await ui.services.podcasts.youtubeVideo(link, token, title: found.title);
    // Listened to: the picture's connections stay out of it.
    ui.services.library.setWatch(episode.podcastId, false);
    return episode;
  }

  Future<void> plays(String what) async {
    await ui.until('$what to load or fail', () => !player.loading && (player.prepared || player.problem != null));
    expect(player.problem, isNull, reason: what);
    expect(player.playing, isTrue, reason: what);
  }

  // All that libmpv would read.
  Future<void> reads(Uri url, String what) async {
    final client = HttpClient();
    final response = await (await client.getUrl(url)).close();
    expect(response.statusCode, HttpStatus.ok, reason: what);
    final read = await response.fold(0, (read, chunk) => read + chunk.length);
    client.close(force: true);
    expect(read, response.contentLength, reason: what);
  }

  void phone(List<AppLifecycleState> states) => states.forEach(ui.tester.binding.handleAppLifecycleStateChanged);
  Future<void> sleep() async {
    phone(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    takeListener(SilentSound.loaded.last.port);
  }

  Future<void> wake() async {
    phone(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    await ui.tester.pump();
  }

  await player.playEpisode(await video('dvideo00003'));
  await plays('a video');

  // Paused, and asleep.
  await player.pause();
  await sleep();
  await wake();
  await player.playEpisode(await video('dvideo00004'));
  await plays('another, after the app slept');
  await reads(SilentSound.loaded.last, 'another, after the app slept');

  var loads = SilentSound.loaded.length;
  Future<void> loadsAgain(Duration at, String what) async {
    await ui.until('$what to load again', () => SilentSound.loaded.length > loads);
    await plays(what);
    expect(player.position, at, reason: what);
    await reads(SilentSound.loaded.last, what);
    expect(SilentSound.loaded.length, loads + 1, reason: what);
    loads = SilentSound.loaded.length;
  }

  await player.seek(const Duration(minutes: 2));
  await sleep();
  await wake();
  await loadsAgain(const Duration(minutes: 2), 'what played when the app slept');

  await player.pause();
  await sleep();
  await wake();
  await player.seek(const Duration(minutes: 3));
  await player.play();
  await loadsAgain(const Duration(minutes: 3), 'what was paused, from elsewhere');

  await player.pause();
  await sleep();
  // From the lock screen.
  await player.play();
  await loadsAgain(const Duration(minutes: 3), 'what was paused');
  await wake();

  // libmpv's own connection went.
  SilentSound.fail();
  await loadsAgain(const Duration(minutes: 3), 'what libmpv lost');

  // Connections that died: nothing is said over them, not even no.
  MediaNetwork.silent = 1;
  await player.playEpisode(await video('dvideo00005'));
  await plays('one over a connection that died');
  await reads(SilentSound.loaded.last, 'one over a connection that died');
  expect(MediaNetwork.silent, 0, reason: 'it happened');

  // No network at all, for longer than loading tries.
  final late = await video('dvideo00006');
  MediaNetwork.gone = true;
  ui.services.youtube.wake();
  await player.playEpisode(late);
  await ui.until('the failure', () => player.problem != null);
  expect(player.problem, contains('Couldn’t reach YouTube'));
  expect(player.playing, isFalse, reason: 'what doesn’t play offers to');
  MediaNetwork.gone = false;
  phone(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
  await wake();
  await ui.until('the video playing by itself', () => player.playing && player.prepared);
  await plays('once the network is back');
});
