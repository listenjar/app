package com.listenjar.desktop;

import android.content.ActivityNotFoundException;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.pm.ResolveInfo;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.widget.Toast;
import androidx.annotation.Keep;
import java.util.ArrayList;

/**
 * Links shared to Listenjar, for lib/shared_links.dart, which calls this
 * through the JNIgen bindings in lib/shared_links.g.dart (tool/jnigen.dart
 * regenerates them): text from the share sheet, a YouTube link opened with
 * the app, a {@code <scheme>://open?url=…} link, or one of the app's addresses
 * ({@code <scheme>://podcasts/…}, lib/links.dart). MainActivity hands over
 * each intent; the links wait here, even from before Dart runs, until Dart
 * takes them, which a ping tells it to do.
 *
 * Whether a YouTube link tapped in another app comes here at all is the
 * listener's to say, in Android's settings: the YouTube app has those links
 * first. Settings' YouTube links (lib/settings_page.dart) asks here whether
 * they do, and opens Android's screens for them.
 */
@Keep
public final class SharedLinks {
    private SharedLinks() {}

    /** A link is waiting. Dart implements it, as an async listener. */
    @Keep
    public interface Listener {
        void arrived();
    }

    private static final ArrayList<String> waiting = new ArrayList<>();
    private static Listener listener;

    /** Pings {@code onArrived} for every link from now on, and once now if any wait. */
    public static void listen(Listener onArrived) {
        boolean any;
        synchronized (SharedLinks.class) {
            listener = onArrived;
            any = !waiting.isEmpty();
        }
        if (any) onArrived.arrived();
    }

    /** The links waiting, oldest first, which no longer wait. */
    public static synchronized String[] take() {
        String[] links = waiting.toArray(new String[0]);
        waiting.clear();
        return links;
    }

    static void add(Intent intent) {
        String text = null;
        if (intent == null) return;
        if (Intent.ACTION_SEND.equals(intent.getAction())) {
            text = intent.getStringExtra(Intent.EXTRA_TEXT);
        } else if (Intent.ACTION_VIEW.equals(intent.getAction())) {
            Uri data = intent.getData();
            if (data != null && ("https".equals(data.getScheme()) || !"sign-in".equals(data.getHost()))) text = data.toString();
        }
        if (text == null) return;
        Listener ping;
        synchronized (SharedLinks.class) {
            waiting.add(text);
            ping = listener;
        }
        if (ping != null) ping.arrived();
    }

    /** The YouTube app, which opens YouTube's links until the listener turns that off. */
    private static final String YOUTUBE = "com.google.android.youtube";

    /**
     * A link of each host the YouTube app opens, the way a tap in any app
     * sends it. YouTube Music's, which its own app opens, isn't one.
     */
    private static final String[] YOUTUBE_LINKS = {
        "https://www.youtube.com/watch?v=jNQXAC9IVRw",
        "https://youtube.com/watch?v=jNQXAC9IVRw",
        "https://m.youtube.com/watch?v=jNQXAC9IVRw",
        "https://youtu.be/jNQXAC9IVRw",
    };

    /**
     * The app Android sends a tap on [link] to with nothing asked, or null
     * where it would ask which.
     */
    private static String opener(Context context, String link) {
        Intent tap = new Intent(Intent.ACTION_VIEW, Uri.parse(link)).addCategory(Intent.CATEGORY_BROWSABLE);
        ResolveInfo to = context.getPackageManager().resolveActivity(tap, PackageManager.MATCH_DEFAULT_ONLY);
        return to == null || to.activityInfo == null ? null : to.activityInfo.packageName;
    }

    /**
     * Whether a YouTube link tapped in any app opens here: Android sends a
     * link of each of YouTube's hosts straight to this app.
     */
    public static boolean opensYouTube(Context context) {
        for (String link : YOUTUBE_LINKS) {
            if (!context.getPackageName().equals(opener(context, link))) return false;
        }
        return true;
    }

    /**
     * Whether the YouTube app still has YouTube's links: it opens one of them
     * with nothing asked, and Android keeps those from this app until the
     * listener turns that off.
     */
    public static boolean youTubeHasLinks(Context context) {
        for (String link : YOUTUBE_LINKS) {
            if (YOUTUBE.equals(opener(context, link))) return true;
        }
        return false;
    }

    /**
     * Opens the Android screen where the listener says which links an app
     * opens, the YouTube app's or this one's: its Open by default on Android
     * 12 and later, its App info before, where Open by default is a row. A
     * toast over it says [hint], what to do there, if there's one.
     */
    public static void openLinkSettings(Context context, boolean youTube, String hint) {
        Uri app = Uri.fromParts("package", youTube ? YOUTUBE : context.getPackageName(), null);
        String action = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
            ? Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS
            : Settings.ACTION_APPLICATION_DETAILS_SETTINGS;
        try {
            context.startActivity(new Intent(action, app).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        } catch (ActivityNotFoundException e) {
            context.startActivity(new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, app).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
        }
        if (hint == null || hint.isEmpty()) return;
        new Handler(Looper.getMainLooper()).post(() -> Toast.makeText(context, hint, Toast.LENGTH_LONG).show());
    }
}
