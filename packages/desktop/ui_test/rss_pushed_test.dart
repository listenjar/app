// Our server sees a new video before any of the listener's devices, and wakes
// their iPhone for it: that show goes first, however lately everything synced,
// and the server hears YouTube was looked at while the rest still syncs.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/schedule.dart' show WokenSchedule;
import 'package:desktop/sync.dart' show FeedPhase;

import 'harness/harness.dart';
import 'harness/phone.dart';
import 'harness/sign_in.dart';

const _email = 'rss-pushed@example.com';
const _password = 'correct horse';
const _shows = 12;

String _playlist(int show) => 'PLrsspushedaaaa${'$show'.padLeft(2, '0')}';
String _video(int show, int n) => 'apush${'$show'.padLeft(2, '0')}${'$n'.padLeft(4, '0')}';
String _url(int show) => 'https://www.youtube.com/playlist?list=${_playlist(show)}';

/// The show once it put out [n] episodes.
Future<void> _publish(int show, int n) =>
  const YouTube().playlist(_playlist(show), [for (var i = 1; i <= n; i++) (id: _video(show, i), title: 'Episode $i')]);

Feed _feed(int show) => Feed(
  id: episodeIdOf(_url(show)),
  title: 'Show $show',
  createdAt: '2026-12-25T00:00:00Z',
  libraryUrl: _url(show),
  inCloud: true,
  source: Source(kind: SourceKind.playlist, url: _url(show)),
);

/// How often the app asked YouTube about [show].
Future<int> _looks(int show) async => (await const YouTube().requests('${_playlist(show)}:0')).length;

void main() => uiTest(
  'an iPhone woken for a new episode brings that show’s first, and says it looked',
  before: (backend) async {
    for (var show = 0; show < _shows; show++) {
      await _publish(show, 1);
    }
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [for (var show = 0; show < _shows; show++) _feed(show)],
    );
  },
  (ui) async {
    final phone = Phone(ui)..address = null;
    final feeds = ui.services.feeds;
    await WokenSchedule().start(feeds, ui.services.podcasts);
    bool upToDate() =>
      !feeds.syncing && feeds.cloud.length == _shows && feeds.cloud.every((f) => feeds.statusOf(f)?.phase == FeedPhase.upToDate);
    Future<bool> up(int show, int n) async => await ui.backend.audio(youTubeVideoUrl(_video(show, n))) != null;

    // An iPhone that can't be given an address syncs all the same, and gives
    // the one it gets the next time it's opened.
    await ui.signIn(_email, _password);
    await ui.until('the first sync', upToDate);
    for (var show = 0; show < _shows; show++) {
      expect(await up(show, 1), isTrue);
    }
    expect(await ui.backend.pushes(_email), isEmpty);
    phone.leaves();
    phone
      ..address = 'cd' * 32
      ..opens();
    await ui.heard('where to wake it', () => ui.backend.pushes(_email), (told) => told.length == 1);
    expect(await ui.backend.pushes(_email), ['cd' * 32]);
    await ui.until('nothing to sync', upToDate);
    phone.leaves();

    // Everything synced a moment ago: only the show it's woken for goes, and
    // one that isn't theirs any more is passed over.
    const news = _shows - 1;
    await _publish(news, 2);
    final before = [for (var show = 0; show < _shows; show++) await _looks(show)];
    await phone.pushes([_feed(news).id, 'gone']);
    expect(await up(news, 2), isTrue);
    final after = [for (var show = 0; show < _shows; show++) await _looks(show)];
    expect(after[news], greaterThan(before[news]));
    expect(after.sublist(0, news), before.sublist(0, news));

    // The server heard so: another device of theirs is told when.
    final device = await ui.backend.device(email: _email, password: _password);
    Future<DateTime> checked(int show) async =>
      DateTime.parse((await device.sync()).feeds.firstWhere((f) => f.id == _feed(show).id).checkedAt!);
    final heard = await checked(news);
    expect(heard.difference(feeds.statusOf(_feed(news))!.checkedAt!).abs(), lessThan(const Duration(seconds: 2)));

    // iOS takes its time back before YouTube said how the next one plays: the
    // server doesn't hear that show was looked at, or it would wake no one more.
    await _publish(news, 3);
    await ui.youtube.gate(_video(news, 3), enabled: true);
    final cut = phone.pushes([_feed(news).id]);
    await phone.asleepUntil('the look-up', () => feeds.statusOf(_feed(news))!.videos.isNotEmpty);
    await phone.tells('stop');
    await cut;
    final next = phone.pushes([_feed(0).id]);
    await phone.asleepUntil('another show to be checked', () async => (await checked(0)).isAfter(heard));
    expect(await checked(news), heard);
    await ui.youtube.gate(_video(news, 3), enabled: false);
    await next;
    expect(await up(news, 3), isTrue);
    expect((await checked(news)).isAfter(heard), isTrue);

    // Signed out, it isn't woken: iOS gives its address up, too.
    phone.opens();
    await ui.services.account.signOut();
    await ui.heard('the server to forget it', () => ui.backend.pushes(_email), (told) => told.isEmpty);
    await ui.until('iOS to forget it', () => phone.address == null);
  },
);
