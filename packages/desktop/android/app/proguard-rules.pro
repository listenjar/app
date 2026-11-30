# App.java reaches these two by name, to move the player's connection from the
# hourly sync's engine to the app's.
-keepclassmembers class com.ryanheise.audioservice.AudioServicePlugin {
    private static ** mediaBrowser;
    private void connect();
}
