// No Windows media controls in a browser (windows_media.dart).
import 'package:audio_service/audio_service.dart';

final class WindowsMedia {
  static Future<WindowsMedia?> start(BaseAudioHandler player) async => null;

  Future<void> dispose() async {}
}
