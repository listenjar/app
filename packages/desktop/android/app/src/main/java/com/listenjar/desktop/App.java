package com.listenjar.desktop;

import android.app.Application;
import android.content.ComponentName;
import android.content.Intent;
import android.content.ServiceConnection;
import androidx.annotation.Keep;
import com.ryanheise.audioservice.AudioService;
import com.ryanheise.audioservice.AudioServicePlugin;
import io.flutter.embedding.engine.FlutterEngineCache;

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
 * lib/android_app.g.dart; tool/jnigen.dart regenerates them), and the sync's
 * engine takes it back as it ends. With the app's engine there already, as
 * while it plays without a window, the bind goes straight through.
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
     * did, goes through.
     */
    public static void playerStarts() {
        App app = App.app;
        if (app == null) return;
        Intent service;
        ServiceConnection connection;
        int flags;
        synchronized (app) {
            if (app.heldConnection == null) return;
            service = app.heldService;
            connection = app.heldConnection;
            flags = app.heldFlags;
            app.release();
        }
        app.bindService(service, connection, flags);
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
