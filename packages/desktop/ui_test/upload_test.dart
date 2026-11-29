// What this device uploads of a YouTube video is a regular M4A. YouTube's own
// is fragments, which AVPlayer and Apple Podcasts may play at twice the
// length, the second half silent; this one's starts with an edit list, as
// YouTube's does at times.
import 'dart:io';

import 'package:desktop/shell.dart' show Section;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'harness/harness.dart';

const _email = 'upload@example.com';
const _password = 'correct horse';
const _playlist = 'PLuploadaaaaaaaaa';

final _feed = Feed(
  id: 'upload-feed',
  title: 'Two seconds',
  createdAt: '2026-11-25T00:00:00Z',
  source: const Source(kind: SourceKind.playlist, url: 'https://www.youtube.com/playlist?list=$_playlist'),
  episodeCount: 1,
  rssUrl: '${const Podcasts().feedOf('Two seconds')}',
);

void main() => uiTest(
  'a video’s audio goes to the Cloud as a regular M4A of its own length',
  before: (backend) async {
    await const YouTube().playlist(_playlist, const [(id: 'aupload0001', title: 'Two seconds')]);
    await backend.account(email: _email, password: _password, plan: Plan.paid, storageLimitBytes: 10000000000, feeds: [_feed]);
  },
  (ui) async {
    final field = find.byType(TextField).hitTestable();
    await ui.sidebar(Section.settings.label);
    await ui.until('the form', () => field.evaluate().length == 2);
    await ui.tester.enterText(field.first, _email);
    await ui.tester.enterText(field.last, _password);
    await ui.tester.pump();
    await ui.click(find.widgetWithText(TextButton, 'Sign in'));

    final feeds = ui.services.feeds;
    await ui.until('the sync to end', () {
      final status = feeds.feeds.isEmpty ? null : feeds.statusOf(feeds.feeds.single);
      if (status?.failed case final failed? when failed > 0) fail('The sync failed: ${status!.error}');
      return status?.added == 1;
    });

    final audio = (await ui.backend.audio(_feed))!;
    expect(_boxes(audio), ['ftyp', 'moov', 'mdat'], reason: 'one index, ahead of one run of samples');

    final file = File('${Directory.systemTemp.path}/listenjar-upload-$pid.m4a')..writeAsBytesSync(audio);
    final told = await Process.run('avmediainfo', [file.path]);
    file.deleteSync();
    final seconds = RegExp(r'^Duration: ([\d.]+) seconds', multiLine: true).firstMatch('${told.stdout}')?[1];
    expect(double.parse(seconds!), closeTo(1.977, 0.001), reason: 'what AVFoundation plays, less the encoder’s delay');
  },
);

/// The types of an MP4's top-level boxes.
List<String> _boxes(Uint8List file) {
  final data = ByteData.sublistView(file);
  final types = <String>[];
  for (var at = 0; at < file.length; at += data.getUint32(at)) {
    types.add(String.fromCharCodes(file, at + 4, at + 8));
  }
  return types;
}
