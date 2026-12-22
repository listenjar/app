// A podcast's video as HLS: the player asks for all of each segment as a range,
// as FFmpeg does. It gets what was fetched ahead of it, as that comes, and the
// host hears of each segment once. MP4 segments, all in one file, it gets as a
// timeline of files that each stand alone: libmpv can't seek in them as HLS.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';

import 'harness/harness.dart';
import 'harness/silent_player.dart';

const _segments = 5;

/// The one that stops halfway until the test has read that half.
const _slow = 1;

/// The start of every MP4 segment, first in the file they share.
final _init = Uint8List(100)..fillRange(0, 100, 0xff);

Uint8List _segment(int index) => Uint8List(64 << 10)..fillRange(0, 64 << 10, index + 1);

Uint8List get _file => Uint8List.fromList([..._init, for (var i = 0; i < _segments; i++) ..._segment(i)]);

void main() => uiTest('an HLS video’s segments come as they’re fetched, each once, and MP4s as a timeline', (ui) async {
  final asked = <String>[];
  final rest = Completer<void>();
  final host = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  addTearDown(() => host.close(force: true));
  final origin = 'http://127.0.0.1:${host.port}';
  host.listen((request) async {
    final (path, response) = (request.uri.path, request.response);
    asked.add(path);
    switch (path) {
      case '/feed.xml':
        response
          ..headers.contentType = ContentType('application', 'rss+xml', charset: 'utf-8')
          ..write('''
<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:podcast="https://podcastindex.org/namespace/1.0"><channel><title>In segments</title><item>
  <title>One</title><guid>one</guid><pubDate>Tue, 01 Dec 2026 00:00:00 GMT</pubDate>
  <enclosure url="$origin/audio.mp3" type="audio/mpeg" length="1"/>
  <podcast:alternateEnclosure type="application/x-mpegurl">
    <podcast:source uri="$origin/video.m3u8"/>
  </podcast:alternateEnclosure>
</item><item>
  <title>Two</title><guid>two</guid><pubDate>Wed, 02 Dec 2026 00:00:00 GMT</pubDate>
  <enclosure url="$origin/audio.mp3" type="audio/mpeg" length="1"/>
  <podcast:alternateEnclosure type="application/x-mpegurl">
    <podcast:source uri="$origin/mp4.m3u8"/>
  </podcast:alternateEnclosure>
</item></channel></rss>'''.trim());
      case '/video.m3u8':
        response
          ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
          ..writeln('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-PLAYLIST-TYPE:VOD');
        for (var i = 0; i < _segments; i++) {
          response.writeln('#EXTINF:6.0,\n$i.ts');
        }
        response.writeln('#EXT-X-ENDLIST');
      case '/mp4.m3u8':
        final size = _segment(0).length;
        response
          ..headers.contentType = ContentType('application', 'vnd.apple.mpegurl')
          ..writeln('#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:6\n#EXT-X-PLAYLIST-TYPE:VOD')
          ..writeln('#EXT-X-MAP:URI="all.mp4",BYTERANGE="${_init.length}@0"');
        for (var i = 0; i < _segments; i++) {
          // Without a start, it follows the one before.
          response.writeln('#EXTINF:6.0,\n#EXT-X-BYTERANGE:$size${i == 0 ? '@${_init.length}' : ''}\nall.mp4');
        }
        response.writeln('#EXT-X-ENDLIST');
      case '/all.mp4':
        final [start, end] = request.headers.value(HttpHeaders.rangeHeader)!.substring('bytes='.length).split('-').map(int.parse).toList();
        response
          ..statusCode = HttpStatus.partialContent
          ..headers.contentType = ContentType('video', 'mp4')
          ..add(Uint8List.sublistView(_file, start, end + 1));
      default:
        final index = int.tryParse(path.substring(1).split('.').first);
        if (index == null) {
          response.statusCode = HttpStatus.notFound;
          break;
        }
        final bytes = _segment(index);
        response
          ..headers.contentType = ContentType('video', 'mp2t')
          ..contentLength = bytes.length
          ..bufferOutput = false;
        if (request.headers.value(HttpHeaders.rangeHeader) == 'bytes=0-') {
          response
            ..statusCode = HttpStatus.partialContent
            ..headers.set(HttpHeaders.contentRangeHeader, 'bytes 0-${bytes.length - 1}/${bytes.length}');
        }
        if (index == _slow && !rest.isCompleted) {
          response.add(Uint8List.sublistView(bytes, 0, bytes.length ~/ 2));
          await rest.future;
          response.add(Uint8List.sublistView(bytes, bytes.length ~/ 2));
        } else {
          response.add(bytes);
        }
    }
    await response.close();
  });

  final player = ui.services.player;
  final show = await ui.services.podcasts.follow(Uri.parse('$origin/feed.xml'), CancellationToken());
  final episodes = {for (final e in ui.services.library.episodes(show.id)) e.title: e};
  await player.playEpisode(episodes['One']!);
  await ui.until('the video playing', () => player.playing && !player.loading);

  final client = HttpClient();
  addTearDown(() => client.close(force: true));
  Future<Uint8List> read(Uri url) async => Uint8List.fromList([await for (final chunk in await (await client.getUrl(url)).close()) ...chunk]);
  final served = SilentSound.loaded.last;
  final playlist = await (await (await client.getUrl(served)).close()).transform(utf8.decoder).join();
  final parts = [for (final line in const LineSplitter().convert(playlist)) if (line.isNotEmpty && !line.startsWith('#')) served.resolve(line)];
  expect(parts, hasLength(_segments));
  for (final (i, part) in parts.indexed) {
    final bytes = _segment(i);
    final response = await (await client.getUrl(part)..headers.set(HttpHeaders.rangeHeader, 'bytes=0-')).close();
    expect(response.statusCode, HttpStatus.partialContent, reason: '$part');
    expect(response.headers.value(HttpHeaders.contentRangeHeader), 'bytes 0-${bytes.length - 1}/${bytes.length}');
    final read = BytesBuilder();
    await for (final chunk in response) {
      read.add(chunk);
      // Its first half is here while the host still holds the other.
      if (i == _slow && read.length >= bytes.length ~/ 2 && !rest.isCompleted) rest.complete();
    }
    expect(read.takeBytes(), bytes, reason: '$part');
  }
  expect(asked.where((path) => path.endsWith('.ts')).toList()..sort(), [for (var i = 0; i < _segments; i++) '/$i.ts']);

  await player.playEpisode(episodes['Two']!);
  await ui.until('the other video playing', () => player.playing && !player.loading && SilentSound.loaded.last != served);
  final [header, first, ...rows] = const LineSplitter().convert(utf8.decode(await read(SilentSound.loaded.last)));
  expect(header, '# mpv EDL v0');
  // A length, and that much of a URL: `%4%http`.
  final named = RegExp(r'%\d+%(http[^,]+)');
  expect(first, startsWith('!mp4_dash,init='));
  expect(await read(Uri.parse(named.firstMatch(first)![1]!)), _init);
  expect(rows, hasLength(_segments));
  for (final (i, row) in rows.indexed) {
    expect(row, endsWith(',length=6.000000'));
    expect(await read(Uri.parse(named.firstMatch(row)![1]!)), _segment(i), reason: row);
  }
});
