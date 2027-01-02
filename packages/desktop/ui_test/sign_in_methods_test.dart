// Settings' sign-in methods, a page over the account's: what signs the
// listener in, a link to change their password, connecting Google, removing
// each, and the last one staying. On a phone, where the page is a long one,
// the way back is there at its end too.
import 'dart:io';

import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart' show LinkDelegate;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'harness/harness.dart';
import 'harness/sign_in.dart';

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

    await ui.signIn('ways@example.com', 'correct horse');
    await ui.until('the account', () => said('Delete account…'));

    await ui.click(find.text(SettingsPane.signInMethods.title));
    await ui.until('the passkey', () => said('iCloud Keychain'));
    expect(find.textContaining('Synced to your devices · added '), findsOneWidget);
    expect(find.text('Connect Google'), findsOneWidget);

    await ui.click(find.text('Change password'));
    await ui.until('the link', () => said('a link to change your password is on its way to ways@example.com'));

    // Google's page goes back to the app with a code, of a Google account of
    // its own making.
    await ui.click(find.text('Connect Google'));
    await ui.until('Google’s page', () => browser.opened.isNotEmpty);
    final client = HttpClient();
    try {
      final page = await (await client.getUrl(Uri.parse(browser.opened.single))..followRedirects = false).close();
      expect(page.statusCode, HttpStatus.found);
      final back = Uri.parse(page.headers.value(HttpHeaders.locationHeader)!);
      final answer = await (await client.getUrl(back)..followRedirects = false).close();
      expect(answer.statusCode, HttpStatus.seeOther);
      expect(Uri.parse(answer.headers.value(HttpHeaders.locationHeader)!).path, '/auth/signed-in');
    } finally {
      client.close(force: true);
    }
    await ui.until('Google connected', () => said('Google is connected'));
    final connected = find.byWidgetPredicate((w) => w is Text && googleEmail.hasMatch(w.data ?? ''));
    await ui.until('the Google account', () => connected.evaluate().isNotEmpty);
    final google = (connected.evaluate().first.widget as Text).data!;
    expect(find.text('Connect another'), findsOneWidget);

    await remove('iCloud Keychain');
    await ui.until('the passkey gone', () => said('Removed “iCloud Keychain”') && find.text('iCloud Keychain').evaluate().isEmpty);

    await remove('password');
    await ui.until('the password gone', () => said('Password removed') && find.text('Set a password').evaluate().isNotEmpty);

    await remove(google);
    await ui.until('the refusal', () => said('Keep at least one way to sign in'));
    expect(find.text(google), findsOneWidget);

    await ui.window(const Size(390, 500));
    await ui.tester.drag(find.text('Passkeys'), const Offset(0, -400));
    await ui.until('the page scrolled', () => find.text('Passkeys').hitTestable().evaluate().isEmpty);
    await ui.click(button('Account'));
    await ui.until('the account again', () => said('Delete account…'));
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
