// Native stand-ins for browser-only playback diagnostics.

bool get isBrowserOnline => true;
bool get isPageVisible => true;
void beginPlaybackMonitoring() {}
void endPlaybackMonitoring() {}
Map<String, Object?>? pageDiagnostics() => null;
