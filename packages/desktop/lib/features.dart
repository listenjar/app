// Feature flags: what is built but not offered. Change one here and hot
// reload.
import 'package:flutter/foundation.dart' show kIsWeb;

/// Whether a show's More menu opens its feed in the listener's other podcast
/// apps (podcast_apps.dart). Copying the feed's link is always there.
const listenInOtherApps = false;

/// Whether this build asks YouTube at all. A browser doesn't: whatever it asks
/// goes out through Listenjar's tunnel, from the server's address, which
/// YouTube turns away (its lookups want a signed-in account, its media servers
/// answer 403). There YouTube's videos play only from the copies Listenjar
/// stores, and the rest of YouTube is the installed app's (youtube.dart's
/// AsksInApp).
const asksYouTube = !kIsWeb;
