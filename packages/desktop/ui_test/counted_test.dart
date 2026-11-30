// Where nothing has to be asked, use is counted from the start, and joined to
// the account signed in.
import 'harness/harness.dart';

const _client = 'counted';
const _email = 'counted@example.com';

void main() => uiTest(
  'use is counted without a question, and joined to the account',
  before: (backend) => backend.account(email: _email, password: 'correct horse'),
  counted: (client: _client, asks: false),
  (ui) async {
    final opened = await ui.heard('it opened', () => told(_client), (t) => t.events.isNotEmpty && t.online.isNotEmpty);
    final install = ui.services.analytics.install;
    expect([for (final e in opened.events) (e.name, e.install)], [('app_opened', install)]);
    expect(find.text('Help make Listenjar better'), findsNothing);

    await ui.services.account.signInWithPassword(_email, 'correct horse');
    await ui.services.sync.sync();
    expect(await ui.heard('who it is', () => ui.backend.installs(_email), (installs) => installs.isNotEmpty), [install]);
  },
);
