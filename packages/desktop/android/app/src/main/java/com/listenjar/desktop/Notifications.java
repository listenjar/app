package com.listenjar.desktop;

import android.Manifest;
import android.app.Activity;
import android.app.PendingIntent;
import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import androidx.annotation.Keep;
import androidx.core.app.NotificationChannelCompat;
import androidx.core.app.NotificationCompat;
import androidx.core.app.NotificationManagerCompat;
import java.lang.ref.WeakReference;

/**
 * New episodes' notifications, for lib/notifications.dart, which calls this
 * through the JNIgen bindings in lib/notifications.g.dart (tool/jnigen.dart
 * regenerates them), from the hourly job's engine too, which has no activity
 * (lib/schedule.dart). Each is a title, a line and a link into the app, which
 * a tap opens as any link opened with Listenjar (SharedLinks.java).
 */
@Keep
public final class Notifications {
    private Notifications() {}

    /** The listener has answered Android. Dart implements it, as an async listener. */
    @Keep
    public interface Listener {
        void answered();
    }

    private static final String CHANNEL = "episodes";
    private static final int ID = 2;
    static final int REQUEST = 0x4C4A;

    // All three on the main thread alone.
    private static WeakReference<Activity> activity = new WeakReference<>(null);
    private static Listener asked;

    /** The newest activity, which is what can ask the listener. */
    static void shownBy(Activity newest) {
        activity = new WeakReference<>(newest);
    }

    /** Whether Android shows Listenjar's notifications of new episodes. */
    public static boolean allowed(Context context) {
        NotificationManagerCompat manager = NotificationManagerCompat.from(context);
        if (!manager.areNotificationsEnabled()) return false;
        NotificationChannelCompat channel = manager.getNotificationChannelCompat(CHANNEL);
        return channel == null || channel.getImportance() != NotificationManagerCompat.IMPORTANCE_NONE;
    }

    /**
     * Has Android ask the listener whether Listenjar may notify, as 13 and
     * later do, and says when they have answered: at once where there's
     * nothing to ask, or Android no longer asks.
     */
    public static void ask(Context context, Listener whenAnswered) {
        new Handler(Looper.getMainLooper()).post(() -> {
            makeChannel(context);
            Activity on = activity.get();
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU || on == null
                    || on.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
                whenAnswered.answered();
                return;
            }
            answered();
            asked = whenAnswered;
            on.requestPermissions(new String[] {Manifest.permission.POST_NOTIFICATIONS}, REQUEST);
        });
    }

    /** MainActivity.kt heard Android's answer. */
    static void answered() {
        Listener listener = asked;
        asked = null;
        if (listener != null) listener.answered();
    }

    /** Posts one, in place of an earlier one with the same [link]. */
    public static void show(Context context, String title, String body, String link) {
        if (!allowed(context)) return;
        makeChannel(context);
        Intent tap = new Intent(Intent.ACTION_VIEW, Uri.parse(link), context, MainActivity.class)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        NotificationManagerCompat.from(context).notify(link, ID, new NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_notification)
                .setColor(0xFF5165EE)
                .setContentTitle(title)
                .setContentText(body)
                .setStyle(new NotificationCompat.BigTextStyle().bigText(body))
                .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
                .setAutoCancel(true)
                // One for each link: the intents differ by it.
                .setContentIntent(PendingIntent.getActivity(
                        context, 0, tap, PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT))
                .build());
    }

    /** Opens Listenjar's notifications in Android's settings: its App info before Android 8. */
    public static void openSettings(Context context) {
        Intent details = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.getPackageName(), null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                context.startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, context.getPackageName())
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                return;
            } catch (ActivityNotFoundException e) {
                // Its App info has them too.
            }
        }
        context.startActivity(details);
    }

    private static void makeChannel(Context context) {
        NotificationManagerCompat.from(context).createNotificationChannel(
                new NotificationChannelCompat.Builder(CHANNEL, NotificationManagerCompat.IMPORTANCE_DEFAULT)
                        .setName("New episodes")
                        .build());
    }
}
