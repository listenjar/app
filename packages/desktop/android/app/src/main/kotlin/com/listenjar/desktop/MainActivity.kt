package com.listenjar.desktop

import android.app.UiModeManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.view.WindowManager
import androidx.core.view.WindowCompat
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.lang.ref.WeakReference

// AudioServiceActivity shares one Flutter engine with the playback service,
// so the player keeps going when the activity goes away.
//
// `listenjar/wakelock`, `listenjar/appearance` and `listenjar/updates` answer
// Dart from the newest activity to show the engine.
//
// Links shared to Listenjar wait in SharedLinks.java for
// lib/shared_links.dart, which takes them over JNI.
class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Notifications.shownBy(this)
        // A recreated activity has already passed its intent on.
        if (savedInstanceState == null) SharedLinks.add(intent)
    }

    // Whether Listenjar may notify, which Notifications.java asked for.
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == Notifications.REQUEST) Notifications.answered()
    }

    // Under the status and navigation bars on every Android, as 15 and later
    // have it. Here, not in Dart: the engine outlives the activity, and
    // Flutter sets a new one's bars its own way as it resumes.
    override fun onPostResume() {
        super.onPostResume()
        WindowCompat.setDecorFitsSystemWindows(window, false)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        SharedLinks.add(intent)
    }

    // lib/wakelock.dart: the screen stays on while a video plays full screen,
    // on this activity's window. The engine outlives the activity: the newest
    // activity to show it answers, and Dart asks again as the app comes back
    // to the front. On the main thread, as every method call is.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val activity = WeakReference(this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "listenjar/wakelock").setMethodCallHandler { call, result ->
            if (call.method != "keep") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val window = activity.get()?.window
            val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            if (call.arguments == true) window?.addFlags(flag) else window?.clearFlags(flag)
            result.success(null)
        }
        // lib/appearance.dart: the mode chosen in Settings, which Android keeps
        // for the launch screen and the system's own parts. Before Android 12
        // those stay as the device is.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "listenjar/appearance").setMethodCallHandler { call, result ->
            if (call.method != "set") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                activity.get()?.getSystemService(UiModeManager::class.java)?.setApplicationNightMode(
                    when (call.argument<String>("appearance")) {
                        "light" -> UiModeManager.MODE_NIGHT_NO
                        "dark" -> UiModeManager.MODE_NIGHT_YES
                        // The app's own is unset: the device's.
                        else -> UiModeManager.MODE_NIGHT_AUTO
                    },
                )
            }
            result.success(null)
        }
        // lib/updates.dart: this runner starts the app again (Restart.java),
        // which the ones before it don't.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "listenjar/updates").setMethodCallHandler { call, result ->
            when (call.method) {
                "state" -> result.success(mapOf("restarts" to true))
                "restart" -> {
                    result.success(null)
                    activity.get()?.let(Restart::now)
                }
                else -> result.notImplemented()
            }
        }
    }
}
