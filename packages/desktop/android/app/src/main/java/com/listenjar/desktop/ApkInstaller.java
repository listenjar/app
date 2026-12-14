package com.listenjar.desktop;

import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageInstaller;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import androidx.annotation.Keep;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.HashSet;
import java.util.Set;

/**
 * Installs Listenjar's own updates, for lib/apk_updates.dart, which calls it
 * through the JNIgen bindings in lib/apk_installer.g.dart (tool/jnigen.dart
 * regenerates them). Dart checks listenjar/desktop's latest release, asks,
 * downloads the APK and checks its SHA-256; this checks that the APK is this
 * app, newer, for this Android and signed with the very certificates this
 * app is, and hands it to PackageInstaller.
 *
 * Android always asks the listener to confirm, as ReVanced Manager does:
 * once Listenjar is its own installer of record (Android 12+) it could
 * update silently, but it would vanish mid-use with nothing to reopen it.
 * Android stops the app to replace it, so success shows as the new version
 * starting.
 *
 * The app runs from Android 7.0 (build.gradle.kts): what Android 8 and 9
 * brought, the per-app "Install unknown apps" and SigningInfo, has its 7.x
 * counterpart, the global "Unknown sources" and PackageInfo.signatures.
 */
@Keep
public final class ApkInstaller {
    private ApkInstaller() {}

    static final String RELEASE_PACKAGE = "com.listenjar.desktop";

    /**
     * How an install went: `confirming`, `installed`, `cancelled`, `refused`
     * (the APK isn't a Listenjar update from Listenjar's key) or `failed`,
     * with why.
     */
    @Keep
    public interface Listener {
        void onStatus(String status, String message);
    }

    private static volatile Listener listener;

    /** A release build of com.listenjar.desktop: debug builds (.dev) don't update themselves. */
    public static boolean updatesItself(Context context) {
        return context.getPackageName().equals(RELEASE_PACKAGE)
            && (context.getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) == 0;
    }

    public static String version(Context context) throws PackageManager.NameNotFoundException {
        String name = own(context, 0).versionName;
        return name == null ? "" : name;
    }

    /** pubspec.yaml's build number, which release manifests compare. */
    public static long build(Context context) throws PackageManager.NameNotFoundException {
        return versionCode(own(context, 0));
    }

    /** Whether "Install unknown apps" allows Listenjar, or before Android 8 "Unknown sources" any app. */
    @SuppressWarnings("deprecation")
    public static boolean canInstall(Context context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) return context.getPackageManager().canRequestPackageInstalls();
        return Settings.Secure.getInt(context.getContentResolver(), Settings.Secure.INSTALL_NON_MARKET_APPS, 0) == 1;
    }

    /** Opens Listenjar's "Install unknown apps" setting, or before Android 8 the Security settings "Unknown sources" is in. */
    public static void askToInstall(Context context) {
        Intent intent = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O
            ? new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + context.getPackageName()))
            : new Intent(Settings.ACTION_SECURITY_SETTINGS);
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
    }

    /**
     * Checks [path] and commits it to PackageInstaller off the calling
     * thread (Flutter's UI thread is Android's main thread); [listener]
     * hears how it goes.
     */
    public static void install(Context context, String path, Listener listener) {
        ApkInstaller.listener = listener;
        Context app = context.getApplicationContext();
        new Thread(() -> {
            File apk = new File(path);
            try {
                check(app, apk);
            } catch (Exception e) {
                report("refused", e.getMessage() == null ? e.toString() : e.getMessage());
                return;
            }
            try {
                commit(app, apk);
            } catch (Exception e) {
                report("failed", e.getMessage() == null ? e.toString() : e.getMessage());
            }
        }, "Listenjar update").start();
    }

    private static PackageInfo own(Context context, int flags) throws PackageManager.NameNotFoundException {
        return context.getPackageManager().getPackageInfo(context.getPackageName(), flags);
    }

    @SuppressWarnings("deprecation")
    private static long versionCode(PackageInfo info) {
        return Build.VERSION.SDK_INT >= Build.VERSION_CODES.P ? info.getLongVersionCode() : info.versionCode;
    }

    /** Refuses an APK Android would refuse, or one not from Listenjar's key. */
    @SuppressWarnings("deprecation")
    private static void check(Context context, File apk) throws PackageManager.NameNotFoundException {
        // Android 9, 10 and early 13 (b/243324820) only collect an archive's
        // certificates when GET_SIGNATURES is set alongside GET_SIGNING_CERTIFICATES;
        // without it, PackageInfo.signingInfo comes back null.
        int signing = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P
            ? PackageManager.GET_SIGNING_CERTIFICATES | PackageManager.GET_SIGNATURES
            : PackageManager.GET_SIGNATURES;
        PackageInfo info = context.getPackageManager().getPackageArchiveInfo(apk.getPath(), signing);
        if (info == null) throw new IllegalArgumentException("The download isn’t an app Android can read.");
        PackageInfo own = own(context, signing);
        if (!own.packageName.equals(info.packageName)) throw new IllegalArgumentException("The download is " + info.packageName + ", not Listenjar.");
        if (versionCode(info) <= versionCode(own)) throw new IllegalArgumentException("The download isn’t newer than this version.");
        int minimum = info.applicationInfo == null ? 0 : info.applicationInfo.minSdkVersion;
        if (minimum > Build.VERSION.SDK_INT) throw new IllegalArgumentException("This version needs a newer Android.");
        Set<String> theirs = signers(info);
        Set<String> ours = signers(own);
        if (theirs.isEmpty()) throw new IllegalArgumentException("Android couldn’t read the download’s signature.");
        if (ours.isEmpty()) throw new IllegalArgumentException("Android couldn’t read this app’s signature.");
        if (!theirs.equals(ours)) throw new IllegalArgumentException("The download isn’t signed with Listenjar’s key.");
    }

    @SuppressWarnings("deprecation")
    private static Set<String> signers(PackageInfo info) {
        Set<String> set = new HashSet<>();
        Signature[] signers = null;
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && info.signingInfo != null) {
            signers = info.signingInfo.getApkContentsSigners();
        }
        if (signers == null || signers.length == 0) {
            signers = info.signatures;
        }
        if (signers != null) for (Signature s : signers) set.add(s.toCharsString());
        return set;
    }

    private static void commit(Context context, File apk) throws Exception {
        PackageInstaller installer = context.getPackageManager().getPackageInstaller();
        PackageInstaller.SessionParams params = new PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL);
        params.setAppPackageName(context.getPackageName());
        params.setSize(apk.length());
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) params.setInstallReason(PackageManager.INSTALL_REASON_USER);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) params.setPackageSource(PackageInstaller.PACKAGE_SOURCE_DOWNLOADED_FILE);
        int id = installer.createSession(params);
        try (PackageInstaller.Session session = installer.openSession(id)) {
            try (OutputStream out = session.openWrite("base.apk", 0, apk.length()); InputStream in = new FileInputStream(apk)) {
                byte[] buffer = new byte[1 << 16];
                for (int n; (n = in.read(buffer)) > 0; ) out.write(buffer, 0, n);
                session.fsync(out);
            }
            // Mutable: PackageInstaller adds the status and its intent (Android 12+ requires saying so).
            int flags = PendingIntent.FLAG_UPDATE_CURRENT;
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags |= PendingIntent.FLAG_MUTABLE;
            PendingIntent status = PendingIntent.getBroadcast(context, id, new Intent(context, Status.class), flags);
            session.commit(status.getIntentSender());
        } catch (Exception e) {
            installer.abandonSession(id);
            throw e;
        }
    }

    private static void report(String status, String message) {
        Listener l = listener;
        if (l != null) l.onStatus(status, message);
    }

    /**
     * PackageInstaller's word on a session (AndroidManifest.xml): opens
     * Android's confirmation when it asks for one, and reports the rest.
     */
    @Keep
    public static final class Status extends BroadcastReceiver {
        @Override
        public void onReceive(Context context, Intent intent) {
            int status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE);
            String message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE);
            switch (status) {
                case PackageInstaller.STATUS_PENDING_USER_ACTION: {
                    // Android 13's own typed one can throw.
                    Intent confirm = Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE
                        ? intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent.class)
                        : intent.getParcelableExtra(Intent.EXTRA_INTENT);
                    if (confirm == null) {
                        report("failed", "Android didn’t ask to confirm.");
                        return;
                    }
                    // Uncaught here, what an installer throws ends the app.
                    try {
                        context.startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK));
                    } catch (RuntimeException e) {
                        report("failed", "Android couldn’t ask to confirm (" + e.getClass().getSimpleName() + ").");
                        return;
                    }
                    report("confirming", null);
                    return;
                }
                // This app's own process ends as Android replaces it, so
                // success rarely gets here.
                case PackageInstaller.STATUS_SUCCESS:
                    report("installed", null);
                    return;
                case PackageInstaller.STATUS_FAILURE_ABORTED:
                    report("cancelled", null);
                    return;
                default:
                    report("failed", message == null ? "Android couldn’t install it (" + status + ")." : message);
            }
        }
    }
}
