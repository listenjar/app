// Signing in with Google on a phone: the person leaves its page for a code,
// and the app sleeps meanwhile. Google still comes back to it.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/sockets.dart';

void main() => uiTest(
  'Google signs in though the app slept',
  before: (backend) => backend.account(email: 'google@example.com', password: ''),
  (ui) async {
    void phone(List<AppLifecycleState> states) => states.forEach(ui.tester.binding.handleAppLifecycleStateChanged);

    // What Google's page goes back to; null when the app isn't there.
    Future<int?> back(Uri google) async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(google.replace(queryParameters: {...google.queryParameters, 'code': 'google@example.com'}));
        return (await request.close()).statusCode;
      } on SocketException {
        return null;
      } finally {
        client.close(force: true);
      }
    }

    await ui.settings(SettingsPane.account);
    Uri? google;
    final signedIn = ui.services.account.signInWithGoogle((url) async => google = url);
    await ui.until('Google’s page', () => google != null && find.text('Finish in your browser').evaluate().isNotEmpty);

    phone(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    takeListener(google!.port);
    expect(await back(google!), isNull);

    phone(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    int? answer;
    for (final waited = Stopwatch()..start(); answer == null && waited.elapsed < const Duration(seconds: 10);) {
      answer = await back(google!);
      await ui.tester.pump(const Duration(milliseconds: 20));
    }
    expect(answer, HttpStatus.ok);
    await signedIn;
    final name = find.byWidgetPredicate((w) => w is Text && w.data == 'google@example.com');
    await ui.until('the account', () => name.evaluate().isNotEmpty);
  },
);
