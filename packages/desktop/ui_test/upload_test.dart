// What this device uploads of a YouTube video is a regular M4A. YouTube's own
// is fragments, which AVPlayer and Apple Podcasts may play at twice the
// length, the second half silent; these start with an edit list, as YouTube's
// do at times. However YouTube's fragments follow one another, and whatever
// few bytes come after the last, the M4A plays as they do, or isn't uploaded:
// what lands first stays, for everyone.
import 'dart:io';

import 'package:desktop/faststart.dart' show NotRewritable;
import 'package:desktop/links.dart' show youTubeVideoUrl;
import 'package:desktop/settings_page.dart' show SettingsPane;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'upload@example.com';
const _password = 'correct horse';

typedef _Shape = ({String name, String? audio, double? seconds});

/// Of two seconds of audio, and half a second's gap at most, what AVFoundation
/// plays, less the encoder's delay; null for what can't be uploaded.
const List<_Shape> _shapes = [
  (name: 'plain', audio: null, seconds: 1.977),
  (name: 'rounded', audio: 'audio/rounded-fragment-times.mp4', seconds: 1.977),
  (name: 'gap', audio: 'audio/fragment-gap.mp4', seconds: 2.468),
  (name: 'unfamiliar', audio: 'audio/unfamiliar-boxes.mp4', seconds: 1.977),
  (name: 'trailing', audio: 'audio/trailing-bytes.mp4', seconds: 1.977),
  (name: 'overlap', audio: 'audio/fragment-overlap.mp4', seconds: null),
];

Feed _feed(_Shape shape) => Feed(
  id: episodeIdOf('https://www.youtube.com/playlist?list=${_playlist(shape)}'),
  title: 'Two seconds, ${shape.name}',
  createdAt: '2026-11-25T00:00:00Z',
  libraryUrl: 'https://www.youtube.com/playlist?list=${_playlist(shape)}',
  inCloud: true,
  source: Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=${_playlist(shape)}'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf('Two seconds, ${shape.name}')}',
);

String _playlist(_Shape shape) => 'PLupload${shape.name}'.padRight(18, 'a');

/// Each shape's one video, of its own.
String _video(_Shape shape) => 'aupload000${_shapes.indexOf(shape)}';

void main() => uiTest(
  'a video’s audio goes to the Cloud as a regular M4A that plays as YouTube’s does, or not at all',
  before: (backend) async {
    for (final shape in _shapes) {
      await const YouTube().playlist(_playlist(shape), [(id: _video(shape), title: 'Two seconds')], audio: shape.audio);
    }
    await backend.account(
      email: _email,
      password: _password,
      plan: Plan.paid,
      storageLimitBytes: 10000000000,
      feeds: [for (final shape in _shapes) _feed(shape)],
    );
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.settings(SettingsPane.account);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    for (final shape in _shapes) {
      final feed = _feed(shape);
      await ui.until('the sync of ${shape.name} to end', () {
        final status = feeds.feeds.any((f) => f.id == feed.id) ? feeds.statusOf(feed) : null;
        if (shape.seconds == null) return status?.failed == 1;
        if (status?.failed case final failed? when failed > 0) fail('The sync of ${shape.name} failed: ${status!.error}');
        return status?.added == 1;
      });

      final audio = await ui.backend.audio(youTubeVideoUrl(_video(shape)));
      if (shape.seconds == null) {
        expect(feeds.statusOf(feed)!.error, isA<NotRewritable>(), reason: shape.name);
        expect(audio, isNull, reason: shape.name);
        continue;
      }
      expect(_boxes(audio!), ['ftyp', 'moov', 'mdat'], reason: '${shape.name}: one index, ahead of one run of samples');

      final file = File('${Directory.systemTemp.path}/listenjar-upload-$pid.m4a')..writeAsBytesSync(audio);
      final decoded = File('${file.path}.wav');
      await Process.run('afconvert', ['-f', 'WAVE', '-d', 'LEI16', file.path, decoded.path]);
      final (told, heard) = (await _seconds(file), await _seconds(decoded));
      file.deleteSync();
      decoded.deleteSync();
      expect(told, closeTo(shape.seconds!, 0.001), reason: shape.name);
      expect(heard, closeTo(told, 0.01), reason: '${shape.name}: the length it says is what there is to hear');
    }
  },
);

/// How long AVFoundation says [file] is.
Future<double> _seconds(File file) async {
  final told = await Process.run('avmediainfo', [file.path]);
  return double.parse(RegExp(r'^Duration: ([\d.]+) seconds', multiLine: true).firstMatch('${told.stdout}')![1]!);
}

/// The types of an MP4's top-level boxes.
List<String> _boxes(Uint8List file) {
  final data = ByteData.sublistView(file);
  final types = <String>[];
  for (var at = 0; at < file.length; at += data.getUint32(at)) {
    types.add(String.fromCharCodes(file, at + 4, at + 8));
  }
  return types;
}
