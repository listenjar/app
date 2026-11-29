// What there is to watch of an episode: its picture at one sharpness or
// several, as YouTube's formats, a feed's files, or an HLS stream's variants
// list them. Nothing here plays; watch.dart chooses among [Rendition]s, and
// player.dart finds them.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math';

import 'package:cancellation_token/cancellation_token.dart';

import 'rss.dart' show userAgent;
import 'youtube.dart' show PictureCodec;

/// Whether pictures draw here. Not on Windows on Arm, where media_kit_video
/// builds without its renderer (windows/CMakeLists.txt): there, everything is
/// listened to.
final showsPictures = Abi.current() != Abi.windowsArm64;

/// A picture of the episode playing, at one sharpness.
final class Rendition {
  const Rendition({
    required this.open,
    this.width = 0,
    this.height = 0,
    this.fps = 30,
    this.bitrate = 0,
    this.codec,
    this.local = false,
    this.metered = false,
  });

  /// Zero when not known until it plays.
  final int width;
  final int height;
  final double fps;

  /// Bits a second; zero when not known.
  final int bitrate;
  final PictureCodec? codec;

  /// On this device.
  final bool local;

  /// Fetched by this app, not by libmpv: transfer.dart's network meter knows
  /// how fast.
  final bool metered;

  /// A URL that plays it, with its part at `from` fetched ahead where that
  /// helps, until the token is cancelled.
  final Future<Uri> Function(CancellationToken token, Duration from) open;

  /// Its sharpness, as viewers know it: the short side.
  int get lines => min(width, height);
  String get name => lines == 0 ? 'Original' : '${lines}p${fps > 40 ? '${fps.round()}' : ''}';
}

/// An HLS stream: what to play for its sound, and its pictures.
typedef Hls = ({Uri sound, List<({Uri url, int width, int height, double fps, int bitrate, PictureCodec? codec})> pictures});

final _soundCodec = RegExp('mp4a|ac-3|ec-3|opus|fLaC');
final _attribute = RegExp(r'([A-Z0-9-]+)=("([^"]*)"|[^,]*)');

/// Reads the HLS playlist at [url]. A player given the whole of it would
/// choose a variant of its own, and fetch the picture for its sound.
Future<Hls> readHls(HttpClient http, Uri url, CancellationToken token) async {
  final request = await http.getUrl(url).asCancellable(token);
  request.headers.set(HttpHeaders.userAgentHeader, userAgent);
  final response = await request.close().asCancellable(token);
  if (response.statusCode != HttpStatus.ok) {
    unawaited(response.listen((_) {}).cancel());
    throw HttpException('The video’s playlist answered HTTP ${response.statusCode}', uri: url);
  }
  final text = await response.transform(const Utf8Decoder(allowMalformed: true)).join().asCancellable(token);
  return parseHls(text, response.redirects.fold(url, (at, redirect) => at.resolveUri(redirect.location)));
}

Hls parseHls(String text, Uri url) {
  Map<String, String> attributes(String line) => {
    for (final m in _attribute.allMatches(line.substring(line.indexOf(':') + 1))) m[1]!: m[3] ?? m[2]!,
  };
  final lines = const LineSplitter().convert(text).map((l) => l.trim()).toList();
  final media = [for (final l in lines) if (l.startsWith('#EXT-X-MEDIA:')) attributes(l)];
  final variants = <({Uri url, Map<String, String> attributes})>[];
  for (final (i, l) in lines.indexed) {
    if (!l.startsWith('#EXT-X-STREAM-INF:')) continue;
    final uri = lines.skip(i + 1).where((l) => l.isNotEmpty && !l.startsWith('#')).firstOrNull;
    if (uri != null) variants.add((url: url.resolve(uri), attributes: attributes(l)));
  }
  // One rendition, with both in it.
  if (variants.isEmpty) return (sound: url, pictures: [(url: url, width: 0, height: 0, fps: 30, bitrate: 0, codec: null)]);
  int bitrate(Map<String, String> v) => int.tryParse(v['AVERAGE-BANDWIDTH'] ?? v['BANDWIDTH'] ?? '') ?? 0;
  bool pictured(Map<String, String> v) =>
    v.containsKey('RESOLUTION') || !v.containsKey('CODECS') || v['CODECS']!.split(',').any((c) => !c.trim().startsWith(_soundCodec));
  variants.sort((a, b) => bitrate(a.attributes).compareTo(bitrate(b.attributes)));
  final pictures = [
    for (final v in variants.reversed)
      // HDR needs the display's help.
      if (pictured(v.attributes) && const {null, 'SDR'}.contains(v.attributes['VIDEO-RANGE']))
        (
          url: v.url,
          width: int.tryParse(v.attributes['RESOLUTION']?.split('x').first ?? '') ?? 0,
          height: int.tryParse(v.attributes['RESOLUTION']?.split('x').last ?? '') ?? 0,
          fps: double.tryParse(v.attributes['FRAME-RATE'] ?? '') ?? 30,
          bitrate: bitrate(v.attributes),
          codec: switch (v.attributes['CODECS'] ?? '') {
            final c when c.contains('avc') => PictureCodec.h264,
            final c when c.contains('vp09') => PictureCodec.vp9,
            final c when c.contains('av01') => PictureCodec.av1,
            _ => null,
          },
        ),
  ];
  // Its sound alone: a rendition of it, or a variant without a picture; else
  // the smallest variant, sound and picture in one.
  final group = variants.last.attributes['AUDIO'];
  final sounds = [for (final m in media) if (m['TYPE'] == 'AUDIO' && m['GROUP-ID'] == group && m['URI'] != null) m];
  final sound = sounds.where((m) => m['DEFAULT'] == 'YES').firstOrNull ?? sounds.firstOrNull;
  return (
    sound: sound != null
      ? url.resolve(sound['URI']!)
      : (variants.where((v) => !pictured(v.attributes)).lastOrNull ?? variants.first).url,
    pictures: pictures,
  );
}
