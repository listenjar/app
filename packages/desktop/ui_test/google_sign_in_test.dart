// Signing in with Google on a phone: the person leaves its page for a code,
// and the app sleeps meanwhile. Google still comes back to it, and the browser
// goes on to the website's page, which joins its visits to this install: on
// every platform, an iPhone's sign-in page over the app too.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';
import 'harness/sockets.dart';

void main() => uiTest(
  'Google signs in though the app slept',
  counted: (client: 'google', asks: false),
  (ui) async {
    void phone(List<AppLifecycleState> states) => states.forEach(ui.tester.binding.handleAppLifecycleStateChanged);

    // Where [url] sends the browser on.
    Future<HttpClientResponse> open(Uri url) async {
      final client = HttpClient();
      try {
        final request = await client.getUrl(url);
        request.followRedirects = false;
        return await request.close();
      } finally {
        client.close(force: true);
      }
    }

    // Where the app, at [back] with Google's code, sends the browser on; null
    // when the app isn't there.
    Future<HttpClientResponse?> arrive(Uri back) async {
      try {
        return await open(back);
      } on SocketException {
        return null;
      }
    }

    await ui.settings(SettingsPane.account);
    Uri? google;
    final signedIn = ui.services.account.signInWithGoogle((url) async => google = url);
    await ui.until('Google’s page', () => google != null && find.text('Finish in your browser').evaluate().isNotEmpty);

    // Google's page goes back to the app with a code, of an account nobody
    // signed in with before.
    final page = await open(google!);
    expect(page.statusCode, HttpStatus.found);
    final back = Uri.parse(page.headers.value(HttpHeaders.locationHeader)!);

    phone(const [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]);
    takeListener(back.port);
    expect(await arrive(back), isNull);

    phone(const [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]);
    HttpClientResponse? answer;
    for (final waited = Stopwatch()..start(); answer == null && waited.elapsed < const Duration(seconds: 10);) {
      answer = await arrive(back);
      await ui.tester.pump(const Duration(milliseconds: 20));
    }
    // On to the website's page, which hands the listener back to this build.
    expect(answer?.statusCode, HttpStatus.seeOther);
    final site = Uri.parse(answer!.headers.value(HttpHeaders.locationHeader)!);
    expect((site.path, site.queryParameters['app']), ('/auth/signed-in', 'listenjar-dev'));
    expect(site.queryParameters['install'], allOf(isNotNull, ui.services.analytics.install));
    await signedIn;
    final name = find.byWidgetPredicate((w) => w is Text && googleEmail.hasMatch(w.data ?? ''));
    await ui.until('the account', () => name.evaluate().isNotEmpty);
  },
);
