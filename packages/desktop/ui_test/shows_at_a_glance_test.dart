// Someone with several shows in RSS feeds: a sync looks at each show at a
// glance, and goes through only the ones that changed since it last had nothing
// to bring up. That finds a video added at the end of a long playlist, past the
// ones a glance lists, and lets go of one taken away.
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/sync.dart' show FeedPhase;

import 'harness/harness.dart';
import 'harness/sign_in.dart';

const _email = 'shows-at-a-glance@example.com';
const _password = 'correct horse';
const _shows = 4;

String _playlist(int show) => 'PLmanyshowsaaaa${'$show'.padLeft(2, '0')}';
String _video(int show, int n) => 'amany${'$show'.padLeft(2, '0')}${'$n'.padLeft(4, '0')}';
String _url(int show) => 'https://www.youtube.com/playlist?list=${_playlist(show)}';

/// The show [show] with the videos [numbers].
Future<void> _publish(int show, Iterable<int> numbers) =>
  const YouTube().playlist(_playlist(show), [for (final n in numbers) (id: _video(show, n), title: 'Episode $n')]);

Feed _feed(int show) => Feed(
  id: episodeIdOf(_url(show)),
  title: 'Show $show',
  createdAt: '2026-12-25T00:00:00Z',
  libraryUrl: _url(show),
  inCloud: true,
  source: Source(kind: SourceKind.playlist, url: _url(show)),
);

/// The show whose playlist is longer than a glance.
const _long = 0;
const _longVideos = 24;

/// How many times each show was gone through, and looked at.
Future<({int through, int looks})> _asked() async {
  var through = 0, looks = 0;
  for (var show = 0; show < _shows; show++) {
    for (final request in await const YouTube().requests('${_playlist(show)}:0')) {
      // The mobile website's client is 2.
      request['client'] == '2' ? looks++ : through++;
    }
  }
  return (through: through, looks: looks);
}

void main() => uiTest(
  'shows sync at a glance, and only what changed is gone through',
  before: (backend) async {
    await _publish(_long, [for (var n = 1; n <= _longVideos; n++) n]);
    for (var show = 1; show < _shows; show++) {
      await _publish(show, [1]);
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
    final feeds = ui.services.feeds;
    bool upToDate() => !feeds.syncing && feeds.cloud.length == _shows && feeds.cloud.every((f) => feeds.statusOf(f)?.phase == FeedPhase.upToDate);

    await ui.signIn(_email, _password);
    await ui.until('the first sync', upToDate);
    // The RSS feeds are there now, and each show had nothing more.
    await feeds.sync();
    expect(upToDate(), isTrue);

    final before = await _asked();
    await feeds.sync();
    final after = await _asked();
    expect(after.looks - before.looks, _shows);
    expect(after.through, before.through, reason: 'nothing changed');

    // Added at the end of the long one, and one taken from another.
    await _publish(_long, [for (var n = 1; n <= _longVideos + 1; n++) n]);
    await _publish(1, [2]);
    await feeds.sync();
    expect((await _asked()).through - after.through, 2, reason: 'only the two that changed');
    expect(await ui.backend.audio(youTubeVideoUrl(_video(_long, _longVideos + 1))), isNotNull);
    expect(await ui.backend.audio(youTubeVideoUrl(_video(1, 2))), isNotNull);
    expect(feeds.statusOf(_feed(1))!.episodes, 1);
  },
);
