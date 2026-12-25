// In-app updates: Sparkle on macOS (macos/Runner/AppDelegate.swift) and
// WinSparkle on Windows (windows/runner/updates.h), over `listenjar/updates`,
// and apk_updates.dart on Android. Each checks listenjar/app's latest
// GitHub release once a day and installs only what is signed with the key
// release builds carry (tool/release.ts; on Android, the APK's own signing
// key); debug and local builds have no key, so no updater. Linux and iOS
// update elsewhere.
//
// The same channel restarts the app, onto a patch or a version that waits
// (patch_notice.dart), on every runner that can start itself again: Mac,
// Windows, Linux and Android. An iPhone's or iPad's app can't.
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'apk_updates.dart' if (dart.library.js_interop) 'apk_updates_web.dart';
import 'log.dart';
import 'os.dart';
import 'plans.dart' show formatBytes;
import 'theme.dart' as brand;

/// What the updater says. [automaticDownloads] is macOS only: WinSparkle
/// and Android always ask before they download. [status] is Android's: what
/// its update is doing, or how it went.
///
/// `ready` is the version that's downloaded and installs when the app quits,
/// where the native updater says (a Mac's Sparkle). `restarts` is whether the
/// runner can quit the app and open it again ([restartToUpdate]): on Linux,
/// which has no updater, all the runner says.
///
/// `found` is Android's too: the newer version that's out, until it's
/// installed or skipped, which [installFoundApk] installs. A Mac's and
/// Windows' updaters keep theirs in their own windows.
typedef UpdateState = ({String version, bool available, bool canCheck, bool automatic, bool? automaticDownloads, String? status, String? ready, bool restarts, ApkFound? found});

/// Whether this platform updates from inside the app at all.
final bool updatesSupported = Platform.isMacOS || Platform.isWindows || Platform.isAndroid;

/// A native updater (Sparkle on macOS) aborted with an error.
final class UpdateException implements Exception {
  const UpdateException(this.message, {this.domain, this.code});
  final String message;
  final String? domain;
  final int? code;
  @override
  String toString() {
    if (domain == null) return message;
    final label = domain == 'SUSparkleErrorDomain' ? 'Sparkle' : domain!;
    return '$label error $code: $message';
  }
}

/// Null until the native side answers, and on platforms without updates.
final updates = ValueNotifier<UpdateState?>(null);

const _channel = MethodChannel('listenjar/updates');
final _log = Logger('updates');

/// Reads the updater's state and follows its changes: Sparkle's own window
/// can turn automatic installs on.
Future<void> startUpdates() async {
  if (Platform.isAndroid) {
    // The update is Dart's (apk_updates.dart); the restart is the runner's.
    var restarts = false;
    void follow() => updates.value = switch (apkUpdates.value) {
      null => null,
      final a => (version: a.version, available: a.available, canCheck: true, automatic: a.automatic, automaticDownloads: null, status: a.status, ready: null, restarts: restarts, found: a.found),
    };
    apkUpdates.addListener(follow);
    // Asked beside the updater's start, which waits for the disk. An engine
    // the playback service started with no activity has nobody to answer:
    // then the notice says how to reopen the app, until the app next starts.
    unawaited(_runnerState().then((state) {
      restarts = state?.restarts ?? false;
      follow();
    }));
    return startApkUpdates();
  }
  if (Platform.isLinux) {
    updates.value = await _runnerState();
    return;
  }
  if (!updatesSupported) return;
  _channel.setMethodCallHandler((call) async {
    switch (call.method) {
      case 'changed':
        updates.value = _parse(call.arguments);
      case 'failed':
        final map = call.arguments is Map ? call.arguments as Map : const {};
        final error = UpdateException(
          map['message'] as String? ?? 'Unknown update error',
          domain: map['domain'] as String?,
          code: map['code'] as int?,
        );
        _log.warning('Update failed', error);
    }
  });
  updates.value = _parse(await _channel.invokeMethod<Object?>('state'));
  _log.info('${updates.value}');
}

/// What the runner says, where the channel came with a later release than
/// the first to take patches (Android, Linux): null on a patch of an older one.
Future<UpdateState?> _runnerState() async {
  try {
    return _parse(await _channel.invokeMethod<Object?>('state'));
  } on MissingPluginException {
    return null;
  }
}

/// Checks now; the native updater shows what it finds in its own window,
/// Android in [UpdatePrompt]. While Android downloads one, stops it.
Future<void> checkForUpdates() => Platform.isAndroid ? checkApkUpdate() : _channel.invokeMethod<void>('check');

Future<void> setAutomaticUpdates(bool enabled) async {
  if (Platform.isAndroid) return setApkAutomatic(enabled);
  updates.value = _parse(await _channel.invokeMethod<Object?>('setAutomatic', enabled));
}

Future<void> setAutomaticDownloads(bool enabled) async =>
  updates.value = _parse(await _channel.invokeMethod<Object?>('setAutomaticDownloads', enabled));

/// Quits the app and opens it again: onto the version that's [UpdateState.ready],
/// installed on the way, or with none onto a patch that waits (patches.dart).
/// Every runner but an iPhone's or iPad's does, from the release that says
/// [UpdateState.restarts]: a Mac's installs the version on the way, the
/// others start again on the patch (Windows' and Android's updaters hand a
/// version to an installer as soon as it's downloaded, so none waits there).
Future<void> restartToUpdate() => _channel.invokeMethod<void>('restart');

/// For `ext.listenjar.state` (main.dart).
Map<String, Object?>? updatesState() => switch (updates.value) {
  null => null,
  final u => {
    'version': u.version,
    'available': u.available,
    'canCheck': u.canCheck,
    'automatic': u.automatic,
    'automaticDownloads': u.automaticDownloads,
    if (u.status != null) 'status': u.status,
    if (u.ready != null) 'ready': u.ready,
    'restarts': u.restarts,
    if (Platform.isAndroid) 'android': apkUpdatesState(),
  },
};

UpdateState _parse(Object? arguments) {
  final map = arguments is Map ? arguments : const {};
  return (
    version: map['version'] as String? ?? '',
    available: map['available'] == true,
    canCheck: map['canCheck'] == true,
    automatic: map['automatic'] == true,
    automaticDownloads: map['automaticDownloads'] as bool?,
    status: null,
    ready: map['ready'] as String?,
    restarts: map['restarts'] == true,
    found: null,
  );
}

/// Asks about each newer Android release apk_updates.dart finds, as
/// Sparkle's window does: install it, not now, or skip this version. After
/// not now, its card stays (patch_notice.dart's UpdateNotice).
final class UpdatePrompt extends StatefulWidget {
  const UpdatePrompt({super.key, required this.child});
  final Widget child;

  @override
  State<UpdatePrompt> createState() => _UpdatePromptState();
}

class _UpdatePromptState extends State<UpdatePrompt> {
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    apkOffer.addListener(_offered);
    WidgetsBinding.instance.addPostFrameCallback((_) => _offered());
  }

  @override
  void dispose() {
    apkOffer.removeListener(_offered);
    super.dispose();
  }

  Future<void> _offered() async {
    final release = apkOffer.value;
    if (release == null || _asking || !mounted) return;
    _asking = true;
    apkOffer.value = null;
    try {
      final answer = await showDialog<_Answer>(context: context, builder: (context) => _ask(context, release));
      switch (answer) {
        case _Answer.update:
          unawaited(installApkUpdate(release));
        case _Answer.skip:
          await skipApkUpdate(release);
        case _Answer.later || null:
      }
    } finally {
      _asking = false;
    }
  }

  Widget _ask(BuildContext context, ApkRelease release) {
    final p = brand.Surface.of(context);
    final text = Theme.of(context).textTheme;
    final current = updates.value?.version ?? '';
    Widget answer(_Answer answer, brand.Tone tone, String label) => TextButton(
      style: p.button(tone),
      onPressed: () => Navigator.pop(context, answer),
      child: Text(label),
    );
    return AlertDialog(
      backgroundColor: p.sheet,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(brand.radiusSheet)),
      title: Text('Listenjar ${release.version} is out', style: text.titleLarge),
      content: Text(
        '${current.isEmpty ? '' : 'You have $current. '}'
        'It downloads here (${formatBytes(release.length)}), then Android asks you to install it. '
        'Playback stops while it installs.',
        style: text.bodyMedium!.copyWith(color: p.fgSoft),
      ),
      // A phone's width: one full-width button each, the update first.
      actions: [
        Column(crossAxisAlignment: CrossAxisAlignment.stretch, spacing: 8, children: [
          brand.accentShadow(enabled: true, child: answer(_Answer.update, brand.Tone.accent, 'Update')),
          answer(_Answer.later, brand.Tone.quiet, 'Not now'),
          answer(_Answer.skip, brand.Tone.quiet, 'Skip this version'),
        ]),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

enum _Answer { update, later, skip }
