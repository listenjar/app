// An update the listener doesn't have yet, said where they look, with the way
// to it a tap away, so nobody has to find it in Settings, or know to quit and
// reopen the app. Two kinds wait for the app's next start: a patch
// (patches.dart), and on a Mac a version Sparkle downloaded, which installs as
// the app quits (updates.dart). A Mac, Windows, Linux and Android start
// themselves again; an iPhone or iPad can't, and says how. The third is a
// version that's out for Android (apk_updates.dart): once the listener says
// not now, this is where it stays until they install or skip it, and where
// they see its download go.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'apk_updates.dart' if (dart.library.js_interop) 'apk_updates_web.dart' show ApkFound, installFoundApk, stopApkUpdate;
import 'os.dart';
import 'patches.dart';
import 'plans.dart' show Notice, formatBytes;
import 'theme.dart' as brand;
import 'ui.dart' show Services;
import 'updates.dart';

/// Whether a patch other than the one running waits for the next start: a
/// newer one, or the release itself once a patch is taken back.
bool patchWaits(Patches? now) => now != null && now.next != now.running;

/// Quits the app and opens it again, on what waits. Tests put their own here.
Future<void> Function() restartApp = restartToUpdate;

/// Installs the version that's out. Tests put their own here.
Future<void> Function() installFound = installFoundApk;

/// Whether [restartApp] works here: every runner but an iPhone's or iPad's
/// restarts the app, from the release that says so. There, and on a patch of
/// an older release, the listener is told to reopen it.
bool get restarts => updates.value?.restarts ?? false;

/// Says a new version is out and installs it, or that an update waits for a
/// restart, and restarts where it can. Nothing while there's neither.
final class UpdateNotice extends StatelessWidget {
  const UpdateNotice({super.key, this.padding = EdgeInsets.zero});

  /// Around the notice, so there is no gap while there's none.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final p = brand.Surface.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([patches, updates]),
      builder: (context, _) {
        // First: installing it takes the app past any patch that waits.
        if (updates.value?.found case final found?) return Padding(padding: padding, child: _found(context, found));
        final version = updates.value?.ready;
        if (version == null && !patchWaits(patches.value)) return const SizedBox.shrink();
        final phone = Platform.isIOS || Platform.isAndroid;
        final player = Services.of(context).player;
        return Padding(
          padding: padding,
          child: Notice(
            title: version == null ? 'An update is ready' : 'Listenjar $version is ready',
            body: restarts
              ? 'Listenjar closes and opens again on the new version.'
              : phone
                ? 'Close Listenjar and open it again to finish updating.'
                : 'Quit Listenjar and open it again to finish updating.',
            actions: [
              if (restarts)
                TextButton(
                  style: p.button(brand.Tone.ink, phone ? brand.ButtonSize.md : brand.ButtonSize.sm),
                  // Paused first, which keeps the episode's place and, on
                  // Android, takes the playback service out of the foreground
                  // before its process ends.
                  onPressed: () => unawaited(player.pause().whenComplete(restartApp)),
                  child: const Text('Restart to update'),
                ),
            ],
          ),
        );
      },
    );
  }

  /// The version that's out: what installing it takes, then how it goes.
  Widget _found(BuildContext context, ApkFound found) {
    final p = brand.Surface.of(context);
    final current = updates.value?.version ?? '';
    return Notice(
      title: 'Listenjar ${found.version} is out',
      body: found.status ?? '${current.isEmpty ? '' : 'You have $current. '}The download is ${formatBytes(found.length)}.',
      // Keyed, so one takes the other's place at once: as one button, its
      // label would fade from white to ink, or back, on the other's ground.
      actions: [
        if (found.stops)
          TextButton(key: const ValueKey('stop'), style: p.button(brand.Tone.quiet), onPressed: stopApkUpdate, child: const Text('Stop'))
        else if (!found.busy)
          TextButton(key: const ValueKey('update'), style: p.button(brand.Tone.ink), onPressed: () => unawaited(installFound()), child: const Text('Update')),
      ],
    );
  }
}
