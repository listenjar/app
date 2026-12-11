// Writing to Listenjar's support, from Settings, the Mac's Help menu and the
// plans sheet's money-back guarantee.

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'os.dart';
import 'patches.dart';
import 'ui.dart';

/// Where listeners write to us, as listenjar.com says too (CONTACT_EMAIL in
/// apps/web/src/components/SiteChrome.tsx).
const supportEmail = 'hello@listenjar.com';

/// What this install runs, as Settings and an email to support say it:
/// `Listenjar 0.2.88 (142) · patch 5`. The number in brackets is the build's,
/// which TestFlight and the stores list it by; the patch, the one running.
Future<String> appVersion() async {
  final info = await PackageInfo.fromPlatform();
  final build = info.buildNumber.isEmpty ? '' : ' (${info.buildNumber})';
  final patch = switch (patches.value?.running) {
    null => '',
    final number => ' · patch $number',
  };
  return 'Listenjar ${info.version}$build$patch';
}

/// Opens a new email to support in the listener's mail app, with the version
/// and the system under what they write: theirs to read, and to delete, before
/// they send it. Copies the address when no mail app opens.
Future<void> contactSupport(BuildContext context) async {
  final body = '\r\n\r\n\r\n${await appVersion()}\r\n$_system';
  // Not Uri's queryParameters: they write spaces as `+`, which mail apps show.
  final email = Uri(
    scheme: 'mailto',
    path: supportEmail,
    query: 'subject=${Uri.encodeComponent('Listenjar support')}&body=${Uri.encodeComponent(body)}',
  );
  bool opened;
  try {
    opened = await launchUrl(email, mode: LaunchMode.externalApplication);
  } on PlatformException {
    // Android, with no mail app.
    opened = false;
  }
  if (!opened && context.mounted) await copyText(context, supportEmail, 'No mail app opened. Copied $supportEmail instead.');
}

String get _system {
  final name = switch (Platform.operatingSystem) {
    'macos' => 'macOS',
    'ios' => 'iOS',
    'android' => 'Android',
    'windows' => 'Windows',
    'linux' => 'Linux',
    final other => other,
  };
  return '$name ${Platform.operatingSystemVersion}';
}
