// A new YouTube.js, as one released while the app runs, takes over from the
// one before while YouTube is being asked: what's on its way finishes, and
// whoever holds the session goes on with it. A listing goes on from where it
// was. One that doesn't start changes nothing.
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/links.dart' show parseYouTubeLink;
import 'package:desktop/youtube.dart' show SourceRef, SourceRefKind;
import 'package:youtubei/youtubei.dart' show BundleError;

import 'harness/harness.dart';
import 'harness/sign_in.dart';

const _email = 'jsupdate@example.com';
const _password = 'correct horse';
const _followed = 'PLjsupdatefollowed';
const _looked = 'PLjsupdatelookedat';

/// Three videos of [page].
List<Map<String, Object?>> _videos(int page) => [
  for (var i = page * 3; i < page * 3 + 3; i++) {'id': 'jsupdate10$i', 'title': 'Number $i', 'duration_seconds': 600},
];

void main() => uiTest(
  'a new YouTube.js takes over without failing what the one before is doing',
  before: (backend) async {
    await const YouTube().listing(_followed, [{'id': 'jsupdate001', 'title': 'Kept', 'duration_seconds': 600}]);
    await const YouTube().listing(_looked, _videos(0), more: [_videos(1)]);
    await backend.account(email: _email, password: _password, plan: Plan.paid);
  },
  (ui) async {
    const youtube = YouTube();
    final library = ui.services.library;
    final podcasts = ui.services.podcasts;
    final token = CancellationToken();
    await ui.signIn(_email, _password);
    await ui.until('the plan', () => podcasts.paid() ?? false);
    final show = await podcasts.followYouTube(parseYouTubeLink('https://www.youtube.com/playlist?list=$_followed')!, token);
    await ui.until('its episode', () => library.podcast(show.id)?.refreshedAt != null);

    final session = await ui.services.youtube.session(token);
    final source = SourceRef(SourceRefKind.playlist, _looked, 'https://www.youtube.com/playlist?list=$_looked');
    final page = await session.firstPage(source, token);
    expect(page.more, isTrue);
    expect(session.goesOn(page), isTrue);

    // While a refresh waits for YouTube.
    final bundle = await File('../youtubei/native/youtubejs.js').readAsBytes();
    for (final replace in [
      () => session.startOver(token, bundle: bundle),
      ui.services.youtube.restart,
    ]) {
      final asked = (await youtube.requests(_followed)).length;
      await youtube.gate('$_followed:0', enabled: true);
      addTearDown(() => youtube.gate('$_followed:0', enabled: false));
      final refreshing = podcasts.refresh(library.podcast(show.id)!);
      await ui.heard('YouTube to be asked', () => youtube.requests(_followed), (r) => r.length > asked);
      await replace();
      await youtube.gate('$_followed:0', enabled: false);
      await refreshing;
      expect(library.podcast(show.id)!.refreshError, isNull);
    }
    expect(await ui.services.youtube.session(token), same(session));

    // Its page was the YouTube.js's before: the next is read from the start.
    expect(session.goesOn(page), isFalse);
    final again = await session.firstPage(source, token);
    final rest = await session.nextPage(again, token);
    expect([for (final v in [...again.videos, ...rest.videos]) v.title], [for (var i = 0; i < 6; i++) 'Number $i']);

    await expectLater(
      session.startOver(token, bundle: Uint8List.fromList('throw new Error("broken")'.codeUnits)),
      throwsA(isA<BundleError>()),
    );
    expect(session.goesOn(again), isTrue, reason: 'it goes on as it was');
    await podcasts.refresh(library.podcast(show.id)!);
    expect(library.podcast(show.id)!.refreshError, isNull);
  },
);
