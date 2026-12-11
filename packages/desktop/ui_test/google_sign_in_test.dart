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

    // Where Google's page goes back to sends the browser on; null when the
    // app isn't there.
    Future<HttpClientResponse?> back(Uri google) async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(google.replace(queryParameters: {...google.queryParameters, 'code': 'google@example.com'}));
        request.followRedirects = false;
        return await request.close();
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
    HttpClientResponse? answer;
    for (final waited = Stopwatch()..start(); answer == null && waited.elapsed < const Duration(seconds: 10);) {
      answer = await back(google!);
      await ui.tester.pump(const Duration(milliseconds: 20));
    }
    // On to the website's page, which hands the listener back to this build.
    expect(answer?.statusCode, HttpStatus.seeOther);
    final page = Uri.parse(answer!.headers.value(HttpHeaders.locationHeader)!);
    expect((page.path, page.queryParameters['app']), ('/auth/signed-in', 'listenjar-dev'));
    await signedIn;
    final name = find.byWidgetPredicate((w) => w is Text && w.data == 'google@example.com');
    await ui.until('the account', () => name.evaluate().isNotEmpty);
  },
);
