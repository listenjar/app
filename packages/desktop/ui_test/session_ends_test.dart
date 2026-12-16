// A session that ends by itself (expired, or signed out everywhere) signs the
// listener out without asking, and the library stays for them to sign in to
// again. Another account signs in to an empty one, and nothing of the last
// one's reaches it.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _first = 'session-ends@example.com';
const _next = 'session-ends-next@example.com';
const _password = 'correct horse';
const _show = 'Followed before the session ended';

void main() => uiTest(
  'a session that ends keeps the library for its account, and the next account starts with none',
  before: (backend) async {
    await backend.account(email: _first, password: _password, plan: Plan.paid);
    await backend.account(email: _next, password: _password, plan: Plan.paid);
  },
  (ui) async {
    final services = ui.services;
    final (account, library, podcasts, sync) = (services.account, services.library, services.podcasts, services.sync);
    final first = await ui.backend.device(email: _first, password: _password);
    final next = await ui.backend.device(email: _next, password: _password);
    final field = find.byType(TextField).hitTestable();

    /// Signs in as [email], and waits for the sync that follows.
    Future<void> signIn(String email) async {
      final before = sync.syncedAt;
      await ui.settings(SettingsPane.account);
      await ui.until('the form', () => field.evaluate().length == 2);
      await ui.tester.enterText(field.first, email);
      await ui.tester.enterText(field.last, _password);
      await ui.tester.pump();
      await ui.click(find.widgetWithText(TextButton, 'Sign in'));
      await ui.until('signed in, and synced', () => account.user?.email == email && sync.syncedAt != before);
    }

    await signIn(_first);
    await podcasts.follow(ui.podcast.feedOf(_show), CancellationToken());
    await ui.heard('the show followed', first.sync, (answer) => answer.follows.isNotEmpty);

    await ui.sessionEnds();
    expect(library.podcasts.map((p) => p.title), [_show]);
    await signIn(_first);
    expect(library.podcasts.map((p) => p.title), [_show]);

    await ui.sessionEnds();
    await signIn(_next);
    expect(library.podcasts, isEmpty);
    expect(find.text(_show), findsNothing);
    final heard = await next.sync();
    expect([...heard.follows, ...heard.episodes], isEmpty);
    // And the first account still follows it.
    expect((await first.sync()).follows, isEmpty);
  },
);
