package com.listenjar.desktop;

import android.app.Application;
import android.content.ComponentName;
import android.content.Intent;
import android.content.ServiceConnection;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import androidx.annotation.Keep;
import com.ryanheise.audioservice.AudioService;
import com.ryanheise.audioservice.AudioServicePlugin;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineCache;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.concurrent.CountDownLatch;

/**
 * The process's Application, which keeps the hourly sync from starting the
 * whole app beside itself.
 *
 * Every Flutter engine gets every plugin, the sync's headless one too
 * (lib/schedule.dart). audio_service's plugin binds its AudioService from the
 * first engine it attaches to, and the service, as Android creates it, starts
 * the app's engine and with it all of main(): the player and the library, open
 * a second time, in a process Android started only to sync.
 *
 * So a bind to AudioService that would be what starts the app's engine waits
 * here. lib/player.dart lets it through when the app's engine starts its
 * player, whatever started that engine (the JNIgen bindings in
 * lib/android_app.g.dart; tool/jnigen.dart regenerates them), as that
 * engine's own, and the sync's engine takes it back as it ends. With the
 * app's engine there already, as while it plays without a window, the bind
 * goes straight through.
 */
@Keep
public final class App extends Application {
    private static App app;

    private Intent heldService;
    private ServiceConnection heldConnection;
    private int heldFlags;

    @Override
    public void onCreate() {
        super.onCreate();
        app = this;
    }

    // audio_service's MediaBrowser binds through the application context,
    // with these arguments. If an Android binds another way, nothing waits
    // and the sync starts the app as it did.
    @Override
    public boolean bindService(Intent service, ServiceConnection connection, int flags) {
        synchronized (this) {
            if (heldConnection == null && startsApp(service)) {
                heldService = service;
                heldConnection = connection;
                heldFlags = flags;
                return true;
            }
        }
        return super.bindService(service, connection, flags);
    }

    @Override
    public void unbindService(ServiceConnection connection) {
        synchronized (this) {
            if (connection == heldConnection) {
                release();
                return;
            }
        }
        super.unbindService(connection);
    }

    /**
     * The app's engine is starting its player: the bind that waited, if one
     * did, goes through, as the app's engine's own.
     */
    public static void playerStarts() {
        App app = App.app;
        if (app == null) return;
        // The plugin keeps its connection on the main thread, Dart's too
        // unless a build unmerges them.
        if (Looper.myLooper() == Looper.getMainLooper()) {
            app.letThrough();
            return;
        }
        CountDownLatch done = new CountDownLatch(1);
        new Handler(Looper.getMainLooper()).post(() -> {
            try {
                app.letThrough();
            } finally {
                done.countDown();
            }
        });
        try {
            done.await();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    // A bind waits only when an engine other than the app's asked for it: the
    // app's own engine is cached by the time its bind gets here. So the
    // plugin's one connection, which every engine shares, answers to the
    // sync's engine, and says nothing of connecting once that engine has
    // ended, as it may at any moment: AudioService.init would wait on it until
    // the activity is next recreated. The app's engine makes its own instead.
    private void letThrough() {
        Intent service;
        ServiceConnection connection;
        int flags;
        synchronized (this) {
            if (heldConnection == null) return;
            service = heldService;
            connection = heldConnection;
            flags = heldFlags;
        }
        if (reconnect()) return;
        // An audio_service put together another way: the sync's engine's
        // connection, as it is.
        synchronized (this) {
            if (connection != heldConnection) return;
            release();
        }
        bindService(service, connection, flags);
    }

    /**
     * Drops the plugin's connection, which has yet to bind, and has the app's
     * engine's plugin make another, through what audio_service 0.18 keeps
     * private (proguard-rules.pro keeps the names); false with nothing
     * changed if it can't.
     */
    private boolean reconnect() {
        FlutterEngine engine = FlutterEngineCache.getInstance().get(AudioServicePlugin.getFlutterEngineId());
        if (engine == null) return false;
        FlutterPlugin plugin = engine.getPlugins().get(AudioServicePlugin.class);
        if (plugin == null) return false;
        try {
            Field browser = AudioServicePlugin.class.getDeclaredField("mediaBrowser");
            Method connect = AudioServicePlugin.class.getDeclaredMethod("connect");
            browser.setAccessible(true);
            connect.setAccessible(true);
            Object waiting = browser.get(null);
            if (waiting == null) return false;
            browser.set(null, null);
            try {
                // Binds in a later turn of the main thread, by when nothing
                // waits here.
                connect.invoke(plugin);
            } catch (ReflectiveOperationException | RuntimeException e) {
                browser.set(null, waiting);
                throw e;
            }
            synchronized (this) {
                release();
            }
            return true;
        } catch (ReflectiveOperationException | RuntimeException e) {
            Log.w("App", "The player's connection stays the sync's", e);
            return false;
        }
    }

    private void release() {
        heldService = null;
        heldConnection = null;
        heldFlags = 0;
    }

    private static boolean startsApp(Intent service) {
        ComponentName to = service.getComponent();
        return to != null
                && AudioService.class.getName().equals(to.getClassName())
                && FlutterEngineCache.getInstance().get(AudioServicePlugin.getFlutterEngineId()) == null;
    }
}
