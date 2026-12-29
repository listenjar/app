// An iPhone suspends the app soon after the listener leaves it. Their RSS
// feeds get new episodes all the same: iOS goes on with the downloads and the
// uploads, and wakes the app in between, and now and then to look for more. It
// takes its time where the app wasn't in front to ask, so the app does it
// itself for as long as it's awake.
import 'dart:async';
import 'dart:io';

import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/net.dart' as net;
import 'package:desktop/schedule.dart' show WokenSchedule;
import 'package:desktop/sync.dart' as sync;
import 'package:desktop/sync.dart' show cloudPartials;
import 'package:desktop/system_transfers.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'harness/harness.dart';
import 'harness/phone.dart';
import 'harness/sign_in.dart';

const _email = 'rss-asleep@example.com';
const _password = 'correct horse';
const _playlist = 'PLrssasleepaaaaaa';

String _video(int n) => 'aasleep${'$n'.padLeft(4, '0')}';

/// The show once it put out [n] episodes, each too long for one request, the
/// last [cutShort] if so.
Future<void> _publish(int n, {bool cutShort = false}) => const YouTube().listing(_playlist, [
  for (var i = 1; i <= n; i++)
    {'id': _video(i), 'title': 'Episode $i', 'media_padding_bytes': 2 * pieceBytes + 1234, if (cutShort && i == n) 'native_media_cut_short': true},
]);

/// How often the app asked YouTube how to play [n].
Future<int> _lookUps(int n) async => [
  for (final r in await const YouTube().requests(_video(n)))
    if ('${r['path']}'.endsWith('/player')) r,
].length;

final _feed = Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=$_playlist'),
  title: 'The morning show',
  createdAt: '2026-12-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=$_playlist',
  inCloud: true,
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
);

void main() => uiTest(
  'RSS feeds get new episodes while the phone has the app asleep, and as it’s opened',
  before: (backend) async {
    await _publish(1);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    // Nothing here gives up by itself: only iOS's word ends a wait.
    net.silence = const Duration(minutes: 5);
    final phone = Phone(ui);
    final feeds = ui.services.feeds;
    await WokenSchedule().start(feeds, ui.services.podcasts);
    expect(phone.wakesFor, isEmpty, reason: 'nobody follows anything yet');

    Future<bool> up(int n) async => await ui.backend.audio(youTubeVideoUrl(_video(n))) != null;
    Iterable<String> did(int n) => phone.did.where((id) => id.contains(_video(n)));

    // In front, iOS does all of it.
    await ui.signIn(_email, _password);
    await ui.heard('the first episode', () => up(1), (up) => up);
    await ui.until('the first sync to end', () => !feeds.syncing);
    expect(did(1), hasLength(4), reason: 'three pieces down and the whole up');
    expect(phone.wakesFor, ['refresh', 'sync']);

    // Woken right after a sync: nothing to do yet.
    phone.leaves();
    final checked = feeds.statusOf(_feed)!.checkedAt;
    await phone.tells('refresh');
    expect(feeds.statusOf(_feed)!.checkedAt, checked);
    expect(phone.heard, isEmpty, reason: 'nothing was under way to stay for');
    expect(await phone.tells('stop'), isNull, reason: 'nor to be woken again for');

    // Woken later, with iOS in no hurry: the new episode is up all the same by
    // the time iOS hears it's done.
    sync.fresh = Duration.zero;
    systemStill = const Duration(milliseconds: 300);
    phone.moves = false;
    await _publish(2);
    await phone.tells('refresh');
    expect(await up(2), isTrue);
    expect(did(2), isEmpty);
    expect(phone.asked, isEmpty, reason: 'the app did what iOS was asked for');

    // iOS takes the time back halfway through. The app lets go at once, and iOS
    // goes on: with the download, and once it woke the app for it, the upload.
    // YouTube isn't asked again.
    await _publish(3);
    MediaNetwork.passes = 4;
    MediaNetwork.silent = 4;
    final cut = phone.tells('refresh');
    await phone.asleepUntil('the download to begin', () => MediaNetwork.silent == 0);
    expect(feeds.syncing, isTrue);
    // Had iOS nothing to transfer, it would wake the app again for the rest, once
    // it has fetched this.
    final again = await http.get(Uri.parse(await phone.tells('stop') as String));
    expect(again.statusCode, HttpStatus.ok);
    await cut.timeout(const Duration(seconds: 10));
    expect(feeds.syncing, isFalse);
    expect(await up(3), isFalse);
    expect(phone.asked, isNotEmpty);
    systemStill = const Duration(minutes: 5);
    final lookUps = await _lookUps(3);
    // It started the app for it: nobody heard how each went.
    phone.appHears = false;
    await phone.move();
    phone.appHears = true;
    unawaited(phone.tells('transferred'));
    await phone.asleepUntil('the app to have iOS upload', () => phone.asked.keys.any((id) => id.contains(_video(3))));
    await phone.tells('stop');
    phone.appHears = false;
    await phone.move();
    phone.appHears = true;
    expect(feeds.syncing, isFalse);
    await phone.tells('transferred');
    expect(await up(3), isTrue);
    expect(feeds.statusOf(_feed)!.episodes, 3);
    expect(await _lookUps(3), lookUps);

    // Opened: nothing to tap. iOS goes by another address on the internet than
    // the app, which is the one YouTube gave the sound to: the app does it.
    await _publish(4);
    phone
      ..moves = true
      ..answers.addAll([403, 403, 403])
      ..opens();
    await ui.heard('the new episode as the app opens', () => up(4), (up) => up);
    await ui.until('the sync to end', () => !feeds.syncing);
    expect(await _lookUps(4), lookUps, reason: 'the address was good');
    expect(phone.asked, isEmpty);
    final partials = Directory('${(await getApplicationCacheDirectory()).path}/$cloudPartials');
    expect(await partials.list().toList(), isEmpty, reason: 'nothing of what went up stays on the phone');

    // Left while it syncs: iOS is asked for time until it's done.
    await _publish(5);
    await ui.youtube.gate(_video(5), enabled: true);
    feeds.syncNow();
    await ui.until('the episode on its way', () => feeds.statusOf(_feed)!.videos.isNotEmpty);
    phone.leaves();
    await phone.asleepUntil('the app to ask iOS for time', () => phone.heard.isNotEmpty);
    expect(phone.heard, ['stay']);
    await ui.youtube.gate(_video(5), enabled: false);
    await phone.asleepUntil('the app to be done', () => phone.heard.length == 2);
    expect(phone.heard, ['stay', 'leave']);
    expect(await up(5), isTrue);

    // YouTube has grown wary of the network: of the address it gives first, only
    // the start comes. iOS never hears of that one: it would be refused with the
    // app asleep.
    await _publish(6, cutShort: true);
    await phone.tells('refresh');
    expect(await up(6), isTrue);
    expect(did(6), hasLength(4), reason: 'each piece once, from the address that works');
    phone.opens();
  },
);
