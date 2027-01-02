// Continue with Apple on a computer: Apple's page opens in the browser, posts
// the person's answer to the API, which sends the browser on to the app,
// which signs in, named as Apple named the person. Settings then lists the
// Apple Account, and keeps it while it is the only way in.
import 'dart:io';

import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart' show LinkDelegate;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'harness/harness.dart';

void main() => uiTest(
  'Apple’s page signs the app in, and Settings lists the Apple Account',
  (ui) async {
    final browser = _Browser();
    UrlLauncherPlatform.instance = browser;
    bool said(String text) => find.textContaining(text).evaluate().isNotEmpty;
    Finder named(String label) => find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == label);

    await ui.settings(SettingsPane.account);
    await ui.click(find.text('Continue with Apple'));
    await ui.until('Apple’s page', () => browser.opened.isNotEmpty && said('Finish in your browser'));

    final client = HttpClient();
    try {
      // Apple's page posts the person's answer to the API, as a form.
      final page = await (await client.getUrl(Uri.parse(browser.opened.single))).close();
      expect(page.statusCode, HttpStatus.ok);
      final form = _Form.parse(await page.transform(const SystemEncoding().decoder).join());
      final posted = await client.postUrl(form.action)
        ..followRedirects = false
        ..headers.contentType = ContentType('application', 'x-www-form-urlencoded')
        ..write(Uri(queryParameters: form.fields).query);
      final api = await posted.close();
      expect(api.statusCode, HttpStatus.seeOther);
      // The API sends the browser on to the app, which sends it on to the
      // website's page that hands the listener back to this build.
      final back = Uri.parse(api.headers.value(HttpHeaders.locationHeader)!);
      expect(back.host, '127.0.0.1');
      final app = await (await client.getUrl(back)..followRedirects = false).close();
      expect(app.statusCode, HttpStatus.seeOther);
      final site = Uri.parse(app.headers.value(HttpHeaders.locationHeader)!);
      expect((site.path, site.queryParameters['app']), ('/auth/signed-in', 'listenjar-dev'));
    } finally {
      client.close(force: true);
    }

    final email = find.byWidgetPredicate((w) => w is Text && googleEmail.hasMatch(w.data ?? ''));
    await ui.until('the account', () => email.evaluate().isNotEmpty);
    // Apple names a person only the first time: the account keeps it.
    expect(find.textContaining(RegExp(r'^Person [a-z0-9]{6}$')), findsOneWidget);

    final address = (email.evaluate().first.widget as Text).data!;
    await ui.settings(SettingsPane.signInMethods);
    await ui.until('the Apple Account', () => said('Apple Account') && find.text('Connect another').evaluate().isNotEmpty);
    await ui.click(named('Remove $address'));
    await ui.click(named('Yes, remove $address'));
    await ui.until('the refusal', () => said('Keep at least one way to sign in'));
  },
);

/// Apple's page: a form that posts itself, with its answer in hidden fields.
final class _Form {
  const _Form(this.action, this.fields);
  final Uri action;
  final Map<String, String> fields;

  static final _action = RegExp(r'<form method="post" action="([^"]+)">');
  static final _field = RegExp(r'<input type="hidden" name="([^"]+)" value="([^"]*)">');

  static _Form parse(String html) => _Form(
    Uri.parse(_unescape(_action.firstMatch(html)!.group(1)!)),
    {for (final field in _field.allMatches(html)) _unescape(field.group(1)!): _unescape(field.group(2)!)},
  );

  /// HTML's character references, as the page writes them.
  static String _unescape(String text) => text.replaceAllMapped(RegExp(r'&(#\d+|amp|lt|gt|quot);'), (match) {
    final name = match.group(1)!;
    return switch (name) {
      'amp' => '&',
      'lt' => '<',
      'gt' => '>',
      'quot' => '"',
      _ => String.fromCharCode(int.parse(name.substring(1))),
    };
  });
}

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
