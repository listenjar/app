package com.listenjar.desktop

import android.content.Intent
import android.os.Bundle
import androidx.core.view.WindowCompat
import com.ryanheise.audioservice.AudioServiceActivity

// AudioServiceActivity shares one Flutter engine with the playback service,
// so the player keeps going when the activity goes away.
//
// Links shared to Listenjar wait in SharedLinks.java for
// lib/shared_links.dart, which takes them over JNI.
class MainActivity : AudioServiceActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A recreated activity has already passed its intent on.
        if (savedInstanceState == null) SharedLinks.add(intent)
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
}
