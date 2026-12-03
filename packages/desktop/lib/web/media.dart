// How a browser's own players (sound_web.dart, picture_web.dart) fetch what
// they play.

/// The `crossorigin` a player fetches [url] with. HLS in CORS mode: Chrome
/// plays a playlist whose segments are on another host only so (Transistor's
/// are), and HLS hosts allow any origin, as players in pages need. Anything
/// else as a page's media is fetched by default, with no say from its host:
/// a podcast's file mostly allows no origin.
String? crossOriginOf(Uri url) => url.path.toLowerCase().endsWith('.m3u8') ? 'anonymous' : null;
