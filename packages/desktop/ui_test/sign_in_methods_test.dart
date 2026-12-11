// Settings' sign-in methods: what signs the listener in, a link to change
// their password, connecting Google, removing each, and the last one staying.
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart' show LinkDelegate;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'harness/harness.dart';

void main() => uiTest(
  'Settings changes the ways to sign in, and keeps the last one',
  before: (backend) => backend.account(
    email: 'ways@example.com',
    password: 'correct horse',
    passkeys: const [Passkey(id: 'ways-passkey', name: 'iCloud Keychain', synced: true, createdAt: '2026-11-03T00:00:00Z')],
  ),
  (ui) async {
    final browser = _Browser();
    UrlLauncherPlatform.instance = browser;
    bool said(String text) => find.textContaining(text).evaluate().isNotEmpty;
    // A button by what a screen reader calls it: every row has a Remove.
    Finder named(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);
    Future<void> remove(String name) async {
      await ui.click(named('Remove $name'));
      await ui.click(named('Yes, remove $name'));
    }

    await ui.settings(SettingsPane.account);
    final field = find.byType(TextField).hitTestable();
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, 'ways@example.com');
    await ui.tester.enterText(field.last, 'correct horse');
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    await ui.until('the passkey', () => said('iCloud Keychain'));
    expect(find.textContaining('Synced to your devices · added '), findsOneWidget);
    expect(find.text('Connect Google'), findsOneWidget);

    await ui.click(find.text('Change password'));
    await ui.until('the link', () => said('a link to change your password is on its way to ways@example.com'));

    // Google's page goes back to the app with a code, which is the Google
    // account's email (mock_backend.dart).
    await ui.click(find.text('Connect Google'));
    await ui.until('Google’s page', () => browser.opened.isNotEmpty);
    final google = Uri.parse(browser.opened.single);
    final client = HttpClient();
    try {
      final back = google.replace(queryParameters: {...google.queryParameters, 'code': 'ways-google@example.com'});
      final request = await client.getUrl(back)..followRedirects = false;
      final answer = await request.close();
      expect(answer.statusCode, HttpStatus.seeOther);
      expect(Uri.parse(answer.headers.value(HttpHeaders.locationHeader)!).path, '/auth/signed-in');
    } finally {
      client.close(force: true);
    }
    await ui.until('Google connected', () => said('Google is connected'));
    await ui.until('the Google account', () => find.text('ways-google@example.com').evaluate().isNotEmpty);
    expect(find.text('Connect another'), findsOneWidget);

    await remove('iCloud Keychain');
    await ui.until('the passkey gone', () => said('Removed “iCloud Keychain”') && find.text('iCloud Keychain').evaluate().isEmpty);

    await remove('password');
    await ui.until('the password gone', () => said('Password removed') && find.text('Set a password').evaluate().isNotEmpty);

    await remove('ways-google@example.com');
    await ui.until('the refusal', () => said('Keep at least one way to sign in'));
    expect(find.text('ways-google@example.com'), findsOneWidget);
  },
);

/// The system's browser, which opens nothing.
final class _Browser extends UrlLauncherPlatform {
  final opened = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}
