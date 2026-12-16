// Feature flags: what is built but not offered. Change one here and hot
// reload.

/// Whether a show's More menu opens its feed in the listener's other podcast
/// apps (podcast_apps.dart). Copying the feed's link is always there.
const listenInOtherApps = false;

/// Whether the iPhone and iPad builds are the App Store's. On, a YouTube
/// episode keeps only its sound offline there (its picture still streams) and
/// plans are bought through in-app purchase. Off, they work as every other
/// platform does: video downloads, and checkout opens in the browser.
const appStore = false;
