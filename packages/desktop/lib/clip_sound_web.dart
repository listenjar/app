// A browser makes no quote videos (quote_video.dart says so in the sheet):
// it has neither libmpv to cut the sound nor the system's encoders.
import 'package:cancellation_token/cancellation_token.dart';
import 'package:video_frames/video_frames.dart' show PcmAudio;

const clipRate = 48000;
const clipChannels = 2;

Future<PcmAudio> cutSound(Uri url, Duration from, Duration to, CancellationToken token) =>
  throw UnsupportedError('Videos are made in the Mac, iPhone and Android apps.');
