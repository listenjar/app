package com.listenjar.desktop;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.os.Process;

/**
 * Starts the app again in a new process, for "Restart to update"
 * (lib/patch_notice.dart, over MainActivity.kt's `listenjar/updates`): a
 * patch that has downloaded runs only from the engine's next start, and the
 * engine lives as long as the process, with or without an activity.
 *
 * A process can't outlive itself to start its successor, and Android lets
 * only an app that's on screen start an activity. So this activity, in a
 * process of its own (AndroidManifest.xml), ends the app's, opens the app as
 * its launcher icon does, and goes, as ProcessPhoenix does. Dart has paused
 * the player by then, which saves its place and takes the playback service
 * out of the foreground.
 */
public final class Restart extends Activity {
    private static final String PID = "pid";

    static void now(Activity from) {
        from.startActivity(new Intent(from, Restart.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK)
                .putExtra(PID, Process.myPid()));
    }

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        int pid = getIntent().getIntExtra(PID, -1);
        // Never this process: a manifest that put both in one would end the
        // restart with the app.
        if (pid > 0 && pid != Process.myPid()) Process.killProcess(pid);
        Intent launch = getPackageManager().getLaunchIntentForPackage(getPackageName());
        if (launch != null) {
            startActivity(launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK | Intent.FLAG_ACTIVITY_CLEAR_TASK));
        }
        finish();
        Runtime.getRuntime().exit(0);
    }
}
