// Where nothing has to be asked, use is counted from the start, on the device
// it's on, and joined to the account signed in.
import 'package:desktop/duckfunnel/models.dart' as duckfunnel;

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
    expect([for (final e in opened.events) (e.name, e.install, e.os, e.device)], [
      ('app_opened', install, duckfunnel.System.macos, duckfunnel.Device.desktop),
    ]);
    expect(opened.events.first.osVersion, isNotNull);
    expect(opened.events.first.osVersion, isNotEmpty);
    expect({for (final o in opened.online) (o.device, o.osVersion)}, {(duckfunnel.Device.desktop, opened.events.first.osVersion)});
    expect(find.text('Help make Listenjar better'), findsNothing);

    await ui.services.account.signInWithPassword(_email, 'correct horse');
    await ui.services.sync.sync();
    expect(await ui.heard('who it is', () => ui.backend.installs(_email), (installs) => installs.isNotEmpty), [install]);
  },
);
