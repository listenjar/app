// Feature flags: what is built but not offered. Change one here and hot
// reload.

/// Whether a show's More menu opens its feed in the listener's other podcast
/// apps (podcast_apps.dart). Copying the feed's link is always there.
const listenInOtherApps = false;

/// Whether a YouTube episode's video can download on iPhone and iPad. When
/// off, only its sound is kept offline there, and its picture still streams.
/// Podcasts' video episodes, and every other platform, download video either
/// way.
const youtubeVideoDownloadsOnIOS = true;
