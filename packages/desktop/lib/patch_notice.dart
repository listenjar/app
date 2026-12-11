// An update that has come and waits for the app's next start, said where the
// listener looks, with the restart a tap away where the app can start itself
// again, so nobody has to know to quit and reopen it. Two kinds wait: a patch
// (patches.dart), and on a Mac a version Sparkle downloaded, which installs as
// the app quits (updates.dart). A Mac, Windows, Linux and Android start
// themselves again; an iPhone or iPad can't, and says how.
import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'os.dart';
import 'patches.dart';
import 'plans.dart' show Notice;
import 'theme.dart' as brand;
import 'ui.dart' show Services;
import 'updates.dart';

/// Whether a patch other than the one running waits for the next start: a
/// newer one, or the release itself once a patch is taken back.
bool patchWaits(Patches? now) => now != null && now.next != now.running;

/// Quits the app and opens it again, on what waits. Tests put their own here.
Future<void> Function() restartApp = restartToUpdate;

/// Whether [restartApp] works here: every runner but an iPhone's or iPad's
/// restarts the app, from the release that says so. There, and on a patch of
/// an older release, the listener is told to reopen it.
bool get restarts => updates.value?.restarts ?? false;

/// Says an update waits for a restart, and restarts where it can. Nothing
/// while none does.
final class UpdateNotice extends StatelessWidget {
  const UpdateNotice({super.key, this.padding = EdgeInsets.zero});

  /// Around the notice, so there is no gap while there's none.
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([patches, updates]),
    builder: (context, _) {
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
                style: brand.button(brand.Tone.ink, brand.ButtonSize.sm),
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
