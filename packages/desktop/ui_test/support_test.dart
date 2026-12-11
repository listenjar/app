// Settings writes to support: an email in the listener's mail app, which says
// what the app and the system are, or the address copied when none opens. And
// it says its version and build under its rows, copied with a tap.
import 'package:flutter/services.dart' show MethodChannel, SystemChannels;
import 'package:url_launcher_platform_interface/link.dart' show LinkDelegate;
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'harness/harness.dart';

void main() => uiTest('Settings emails support', before: (_) async {
  // Before the app starts: Settings reads its version as it's built.
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('dev.fluttercommunity.plus/package_info'),
    (call) async => {'appName': 'Listenjar', 'packageName': 'com.listenjar', 'version': '1.2.3', 'buildNumber': '4'},
  );
}, (ui) async {
  final system = _System();
  UrlLauncherPlatform.instance = system;
  String? copied;
  ui.tester.binding.defaultBinaryMessenger
    .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });

  await ui.sidebar('Settings');
  await ui.click(find.text('Email support'));
  await ui.until('the email', () => system.opened.isNotEmpty);
  final email = Uri.parse(system.opened.single);
  expect((email.scheme, email.path), ('mailto', 'hello@listenjar.com'));
  // As mail apps read it, which take `+` for itself.
  final fields = {for (final [name, value] in email.query.split('&').map((f) => f.split('='))) name: Uri.decodeComponent(value)};
  expect(fields['subject'], 'Listenjar support');
  expect(fields['body'], contains('\r\nListenjar 1.2.3 (4)\r\nmacOS '));
  expect(copied, isNull);

  system.hasMail = false;
  await ui.click(find.text('Email support'));
  await ui.until('what happened instead', () => find.textContaining('Copied hello@listenjar.com').evaluate().isNotEmpty);
  expect(copied, 'hello@listenjar.com');

  copied = null;
  await ui.click(find.byTooltip('Copy address'));
  expect(copied, 'hello@listenjar.com');

  // The version and its build, as TestFlight lists it.
  final version = find.byTooltip('Copy version');
  await ui.until('the version', () => find.text('Listenjar 1.2.3 (4)').evaluate().isNotEmpty);
  await ui.tester.ensureVisible(version);
  await ui.click(version);
  expect(copied, 'Listenjar 1.2.3 (4)');
});

/// The system links open in, which has a mail app unless it says not.
final class _System extends UrlLauncherPlatform {
  final opened = <String>[];
  var hasMail = true;

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    if (hasMail) opened.add(url);
    return hasMail;
  }
}
