// Rewrites YouTube's AAC audio as a regular M4A before it is kept or
// uploaded (downloads.dart, sync.dart). YouTube sends a fragmented MP4 made
// for DASH: its moov holds no samples, and each fragment (moof, then mdat)
// indexes its own. A player that wants the whole index up front reads
// through the whole file first: AVPlayer, and Apple Podcasts with it, does,
// and reports about twice the real duration. A regular file indexes every
// sample in one moov ahead of the samples, so a player starts after its
// first bytes, as with ffmpeg's `-c copy -movflags +faststart`.
//
// Pure Dart, so it runs the same on every platform. Two passes, file to
// file, never holding the audio in memory: the first reads the fragment
// headers into one sample table (ISO/IEC 14496-12: stts, stsc, stsz, stco),
// the second writes ftyp, moov and a single mdat, copying each run of
// samples in order (one chunk per run). An edit list, which skips the
// encoder's delay ahead of the audio, stays, with how long it plays written
// out: a fragmented file's may leave that open.
//
// What lands first stays, for everyone, so it has to play as YouTube's does in
// every player. Boxes this doesn't know, it skips, as the standard has it; a
// gap between fragments becomes silence (_Track._reach). What might play
// otherwise (encryption, another track, fragments that overlap or aren't in
// order) can't be rewritten, and the log says why.
//
// The video's chapters go in too, as podcast apps read them: a QuickTime
// chapter track (a disabled text track the audio names in tref `chap`,
// Apple's) and Nero's chpl in udta (everyone else's), laid out as ffmpeg
// lays them out. Their titles lead the mdat, so the moov and the titles are
// all in the file's first bytes: a player, or listenjar.com's
// /media/<key>/chapters, reads them with one range request.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:logging/logging.dart';

import 'chapters.dart';

final _log = Logger('faststart');

/// [file], YouTube's AAC as downloaded (`audio/mp4`), rewritten as a
/// regular M4A next to it with [chapters] in it; the caller deletes or keeps
/// the copy. Throws [NotRewritable] when [file] isn't a fragmented MP4 this
/// can rewrite.
Future<File> faststart(File file, CancellationToken token, {List<Chapter> chapters = const []}) async {
  final output = rewriteOf(file);
  try {
    final stopwatch = Stopwatch()..start();
    await _rewrite(file, output, token, chapters);
    _log.fine('Rewrote ${file.path} in ${stopwatch.elapsedMilliseconds} ms');
    return output;
  } on Object catch (e) {
    try {
      await output.delete();
    } on PathNotFoundException {
      // Failed before writing.
    }
    if (e is! FormatException && e is! RangeError) rethrow;
    _log.warning('Can’t rewrite ${file.path}: $e');
    throw NotRewritable('$e');
  }
}

/// Where [faststart] rewrites [file] to.
File rewriteOf(File file) => File('${file.path}.m4a');

/// YouTube sent audio that [faststart] can't make a regular M4A of.
final class NotRewritable implements Exception {
  const NotRewritable(this.reason);

  /// What [faststart] met in the file, for its report (diagnostics.dart).
  final String reason;
  @override
  String toString() => 'YouTube sent this video’s audio in a form Listenjar can’t read yet';
}

/// An edit: [duration] of the movie, in its timescale (0 for as long as the
/// media lasts), that plays the media from [start], in the media's, or
/// nothing when that is -1.
typedef _Edit = ({int duration, int start});

/// A run of samples in the input, or of [silence]s in none: one chunk in the
/// output.
typedef _Run = ({int offset, int length, int count, int description, Uint8List? silence});

/// Seconds. Past it, a fragment's time is taken for wrong.
const _longestGap = 12 * 60 * 60;

Future<void> _rewrite(File input, File output, CancellationToken token, List<Chapter> chapters) async {
  final raf = await input.open();
  try {
    final length = await raf.length();
    _Track? track;
    final mdats = <(int, int)>[];

    // Pass 1: the top-level boxes, reading moov and each moof.
    var at = 0;
    while (at < length) {
      token.throwIfCancelled();
      await raf.setPosition(at);
      final head = ByteData.sublistView(await raf.read(16));
      // Fewer bytes than a box's header after the last box: padding, none
      // of the audio, which is all in the boxes before.
      if (head.lengthInBytes < 8) break;
      var size = head.getUint32(0);
      final type = _type(head, 4);
      var header = 8;
      if (size == 1) {
        size = head.getU64(8);
        header = 16;
      } else if (size == 0) {
        size = length - at;
      }
      if (size < header || at + size > length) throw FormatException('truncated $type box');
      Future<ByteData> payload() async {
        if (size > 64 << 20) throw FormatException('$type box of $size bytes');
        await raf.setPosition(at + header);
        final bytes = await raf.read(size - header);
        if (bytes.length != size - header) throw FormatException('truncated $type box');
        return ByteData.sublistView(bytes);
      }

      switch (type) {
        case 'moov':
          if (track != null) throw const FormatException('two moov boxes');
          track = _Track(await payload());
        case 'moof':
          if (track == null) throw const FormatException('moof before moov');
          track.fragment(await payload(), at);
        case 'mdat':
          mdats.add((at + header, at + size));
        default:
        // ftyp, sidx, free: nothing the regular file needs.
      }
      at += size;
    }
    if (track == null) throw const FormatException('no moov');
    if (track.runs.isEmpty) throw const FormatException('no fragments');
    track.checkInside(mdats);

    // Pass 2: ftyp, moov, then the chapter titles and the samples in one mdat.
    final ftyp = _box('ftyp', [_fourcc('M4A '), _u32(0x200), _fourcc('M4A '), _fourcc('isom'), _fourcc('mp42')]);
    final marks = _marks(chapters, track.milliseconds);
    final titles = marks.fold<int>(0, (sum, mark) => sum + mark.sample.length);
    final samples = titles + track.runs.fold<int>(0, (sum, run) => sum + run.length);
    final mdatHeader = samples + 8 > 0xffffffff
      ? (ByteData(16)
          ..setUint32(0, 1)
          ..setUint32(4, 0x6d646174 /* mdat */)
          ..setU64(8, samples + 16))
      : (ByteData(8)
          ..setUint32(0, samples + 8)
          ..setUint32(4, 0x6d646174 /* mdat */));
    var wide = false;
    var moov = track.moov(0, marks, wide: false);
    final lastOffset = ftyp.length + moov.length + mdatHeader.lengthInBytes + samples - track.runs.last.length;
    if (lastOffset > 0xffffffff) {
      wide = true;
      moov = track.moov(0, marks, wide: true);
    }
    moov = track.moov(ftyp.length + moov.length + mdatHeader.lengthInBytes, marks, wide: wide);

    final out = await output.open(mode: FileMode.write);
    try {
      await out.writeFrom(ftyp);
      await out.writeFrom(moov);
      await out.writeFrom(Uint8List.sublistView(mdatHeader));
      for (final mark in marks) {
        await out.writeFrom(mark.sample);
      }
      final buffer = Uint8List(1 << 20);
      for (final run in track.runs) {
        token.throwIfCancelled();
        if (run.silence case final silence?) {
          await out.writeFrom(Uint8List.fromList([for (var i = 0; i < run.count; i++) ...silence]));
          continue;
        }
        await raf.setPosition(run.offset);
        var left = run.length;
        while (left > 0) {
          final n = await raf.readInto(buffer, 0, min(left, buffer.length));
          if (n == 0) throw const FormatException('file ended inside samples');
          await out.writeFrom(buffer, 0, n);
          left -= n;
        }
      }
    } finally {
      await out.close();
    }
  } finally {
    await raf.close();
  }
}

/// The one track of a fragmented MP4: its moov, the defaults its fragments
/// fall back on (trex), and the sample table gathered from them.
final class _Track {
  _Track(ByteData moov) : _moov = _children(moov) {
    final mvhd = _one(_moov, 'mvhd');
    _movieTimescale = _mid32(mvhd.data);
    final trak = _one(_moov, 'trak');
    final trakBoxes = _children(trak.data);
    if (trakBoxes.any((b) => b.type == 'edts')) _edits = _editList(_one(_children(_one(trakBoxes, 'edts').data), 'elst').data);
    _id = _mid32(_one(trakBoxes, 'tkhd').data);
    final mdhd = _one(_children(_one(trakBoxes, 'mdia').data), 'mdhd').data;
    _mediaTimescale = _mid32(mdhd);
    _declared = _durationOf(mdhd);
    final stbl = _stblOf(_moov);
    for (final box in stbl) {
      if (const {'stts', 'stsc', 'stco', 'co64'}.contains(box.type) && box.data.getUint32(4) != 0 ||
          const {'stsz', 'stz2'}.contains(box.type) && box.data.getUint32(8) != 0) {
        throw FormatException('samples in the moov ${box.type}');
      }
    }
    // Encrypted, it's an enca.
    for (final entry in _children(ByteData.sublistView(_one(stbl, 'stsd').data, 8))) {
      if (entry.type != 'mp4a') throw FormatException('${entry.type} audio');
    }
    if (_movieTimescale == 0 || _mediaTimescale == 0) throw const FormatException('zero timescale');
    final trex = _children(_one(_moov, 'mvex').data).where((b) => b.type == 'trex' && b.data.getUint32(4) == _id).firstOrNull;
    if (trex != null) {
      _defaultDescription = trex.data.getUint32(8);
      _defaultDuration = trex.data.getUint32(12);
      _defaultSize = trex.data.getUint32(16);
      _defaultFlags = trex.data.getUint32(20);
    }
  }

  final List<_Box> _moov;
  late final int _movieTimescale;
  late final int _mediaTimescale;

  /// How long the moov says the audio is, in the media's timescale; 0 when it doesn't.
  late final int _declared;
  late final int _id;
  List<_Edit> _edits = const [];
  int? _defaultDescription;
  int? _defaultDuration;
  int? _defaultSize;
  int? _defaultFlags;

  final runs = <_Run>[];
  final _sizes = <int>[];
  final _sttsCounts = <int>[];
  final _sttsDeltas = <int>[];
  var _duration = 0;

  /// When the first sample starts.
  var _decodeStart = 0;

  /// Adds the samples of the moof at [moofOffset] in the file.
  void fragment(ByteData moof, int moofOffset) {
    final traf = _children(_one(_children(moof), 'traf').data);

    // tfhd: where the data is, and this fragment's defaults.
    final tfhd = _one(traf, 'tfhd').data;
    final tfhdFlags = tfhd.getUint32(0) & 0xffffff;
    if (tfhd.getUint32(4) != _id) throw const FormatException('fragment of another track');
    if (tfhdFlags & 0x10000 != 0) throw const FormatException('empty fragment duration');
    var at = 8;
    int field32() => tfhd.getUint32((at += 4) - 4);
    // Without a base-data-offset, the data is relative to the moof: the
    // only traf is the first, so default-base-is-moof changes nothing.
    final base = tfhdFlags & 0x1 != 0 ? tfhd.getU64((at += 8) - 8) : moofOffset;
    final description = tfhdFlags & 0x2 != 0 ? field32() : _defaultDescription;
    final defaultDuration = tfhdFlags & 0x8 != 0 ? field32() : _defaultDuration;
    final defaultSize = tfhdFlags & 0x10 != 0 ? field32() : _defaultSize;
    final defaultFlags = tfhdFlags & 0x20 != 0 ? field32() : _defaultFlags;
    if (description == null || description == 0) throw const FormatException('no sample description');

    // tfdt: when the fragment starts; without one, where the last one ended.
    final tfdt = traf.where((b) => b.type == 'tfdt').firstOrNull?.data;
    if (tfdt != null) _reach(tfdt.getUint8(0) == 1 ? tfdt.getU64(4) : tfdt.getUint32(4));

    var next = base;
    for (final trun in traf.where((b) => b.type == 'trun').map((b) => b.data)) {
      final flags = trun.getUint32(0) & 0xffffff;
      final count = trun.getUint32(4);
      var at = 8;
      final offset = flags & 0x1 != 0 ? base + trun.getInt32((at += 4) - 4) : next;
      final firstFlags = flags & 0x4 != 0 ? trun.getUint32((at += 4) - 4) : null;
      var length = 0;
      for (var i = 0; i < count; i++) {
        final duration = flags & 0x100 != 0 ? trun.getUint32((at += 4) - 4) : defaultDuration;
        final size = flags & 0x200 != 0 ? trun.getUint32((at += 4) - 4) : defaultSize;
        var sampleFlags = flags & 0x400 != 0 ? trun.getUint32((at += 4) - 4) : defaultFlags;
        if (i == 0 && firstFlags != null) sampleFlags = firstFlags;
        if (flags & 0x800 != 0 && trun.getInt32((at += 4) - 4) != 0) throw const FormatException('composition offsets');
        if (duration == null || size == null) throw const FormatException('sample without a duration or size');
        // is_non_sync_sample: every AAC sample is a sync sample, so there is no stss.
        if ((sampleFlags ?? 0) & 0x10000 != 0) throw const FormatException('non-sync sample');
        _sample(size, duration);
        length += size;
      }
      if (count > 0) runs.add((offset: offset, length: length, count: count, description: description, silence: null));
      next = offset + length;
    }
  }

  void _sample(int size, int duration) {
    _sizes.add(size);
    if (_sttsDeltas.isNotEmpty && _sttsDeltas.last == duration) {
      _sttsCounts.last++;
    } else {
      _sttsCounts.add(1);
      _sttsDeltas.add(duration);
    }
    _duration += duration;
  }

  /// The next fragment starts at [time], after a gap when that's past the
  /// samples before it. YouTube rounds some of these times, so one can be a
  /// tick off either way: what is nearer to no gap than to a sample's is none.
  /// A gap is filled with silence, so that what follows, chapters and
  /// YouTube's picture too, stays at its time. ISO/IEC 14496-12 (8.8.12) would
  /// have the last sample last until then, which AVFoundation doesn't heed: it
  /// plays on at once.
  void _reach(int time) {
    if (_sizes.isEmpty) {
      _decodeStart = time;
      return;
    }
    final end = _decodeStart + _duration;
    final gap = time - end;
    final sample = _sttsDeltas.first;
    if (gap == 0 || gap.abs() * 2 < sample) return;
    if (gap < 0) throw FormatException('fragment at $time, in the samples up to $end');
    if (sample == 0 || gap > _longestGap * _mediaTimescale || _declared > 0 && time > _decodeStart + _declared) {
      throw FormatException('fragment at $time, long after $end');
    }
    final description = runs.last.description;
    final silence = _silence(_one(_stblOf(_moov), 'stsd').data, description);
    final count = (gap + sample ~/ 2) ~/ sample;
    for (var i = 0; i < count; i++) {
      _sample(silence.length, sample);
    }
    runs.add((offset: 0, length: silence.length * count, count: count, description: description, silence: silence));
    _log.info('Filled $gap ticks from $end with $count silent samples');
  }

  /// Throws unless every run of samples lies inside an mdat.
  void checkInside(List<(int, int)> mdats) {
    var m = 0;
    for (final run in runs.where((run) => run.silence == null)) {
      if (m < mdats.length && run.offset < mdats[m].$1) m = 0;
      while (m < mdats.length && mdats[m].$2 <= run.offset) {
        m++;
      }
      if (m == mdats.length || run.offset < mdats[m].$1 || run.offset + run.length > mdats[m].$2) {
        throw FormatException('samples at ${run.offset} outside any mdat');
      }
    }
  }

  /// How long the audio plays, in milliseconds.
  int get milliseconds => _movieDuration * 1000 ~/ _movieTimescale;

  /// How long the audio plays, in the movie's timescale: its edits, if any,
  /// else all of it.
  int get _movieDuration => _edits.isEmpty ? _inMovie(_duration) : _played.fold(0, (sum, edit) => sum + edit.duration);

  int _inMovie(int media) => (media * _movieTimescale + _mediaTimescale ~/ 2) ~/ _mediaTimescale;

  /// [_edits], each as long as it plays.
  List<_Edit> get _played => [
    for (final (:duration, :start) in _edits)
      if (start == -1)
        (duration: duration, start: start)
      else if (start >= _duration)
        throw const FormatException('edit past the audio')
      else
        (duration: duration == 0 ? _inMovie(_duration - start) : min(duration, _inMovie(_duration - start)), start: start),
  ];

  /// The regular moov, its chunks starting at [dataStart] in the output, the
  /// titles of [marks] first, then the audio's; [wide] chunk offsets (co64)
  /// when they pass 4 GiB.
  Uint8List moov(int dataStart, List<_Mark> marks, {required bool wide}) {
    final movieDuration = _movieDuration;
    final mvhd = _one(_moov, 'mvhd').data;
    // The chapter track's ID: the next free one, which the mvhd then moves on.
    final chapterId = max(mvhd.getUint32(mvhd.lengthInBytes - 4), _id + 1);
    final titles = marks.fold<int>(0, (sum, mark) => sum + mark.sample.length);
    final hasUdta = _moov.any((b) => b.type == 'udta');
    return _rebuild('moov', _moov, (box) => switch (box.type) {
      'mvhd' => marks.isEmpty ? _withDuration(box, 4, movieDuration) : _withNextTrack(_withDuration(box, 4, movieDuration), chapterId + 1),
      'mvex' => Uint8List(0),
      'udta' when marks.isNotEmpty => _rebuild('udta', _children(box.data), (box) => null, extra: [_chpl(marks)]),
      'trak' => _rebuild('trak', _children(box.data), (box) => switch (box.type) {
        'tkhd' when marks.isNotEmpty => _join([_withDuration(box, 8, movieDuration), _box('tref', [_box('chap', [_u32(chapterId)])])]),
        'tkhd' => _withDuration(box, 8, movieDuration),
        'edts' => _box('edts', [_elst(_played)]),
        'mdia' => _rebuild('mdia', _children(box.data), (box) => switch (box.type) {
          'mdhd' => _withDuration(box, 4, _duration),
          'minf' => _rebuild('minf', _children(box.data), (box) => switch (box.type) {
            'stbl' => _stbl(box, dataStart + titles, wide),
            _ => null,
          }),
          _ => null,
        }),
        _ => null,
      }),
      _ => null,
    }, extra: [
      if (marks.isNotEmpty) _chapterTrak(marks, id: chapterId, movieDuration: movieDuration, milliseconds: milliseconds, dataStart: dataStart, wide: wide),
      if (marks.isNotEmpty && !hasUdta) _box('udta', [_chpl(marks)]),
    ]);
  }

  Uint8List _stbl(_Box stbl, int dataStart, bool wide) {
    final boxes = _children(stbl.data);

    final stts = ByteData(8 + _sttsCounts.length * 8)..setUint32(4, _sttsCounts.length);
    for (var i = 0; i < _sttsCounts.length; i++) {
      stts
        ..setUint32(8 + i * 8, _sttsCounts[i])
        ..setUint32(12 + i * 8, _sttsDeltas[i]);
    }

    final stsc = <int>[];
    for (var i = 0; i < runs.length; i++) {
      final run = runs[i];
      if (i > 0 && runs[i - 1].count == run.count && runs[i - 1].description == run.description) continue;
      stsc.addAll([i + 1, run.count, run.description]);
    }
    final stscBox = ByteData(8 + stsc.length * 4)..setUint32(4, stsc.length ~/ 3);
    for (var i = 0; i < stsc.length; i++) {
      stscBox.setUint32(8 + i * 4, stsc[i]);
    }

    final stsz = ByteData(12 + _sizes.length * 4)..setUint32(8, _sizes.length);
    for (var i = 0; i < _sizes.length; i++) {
      stsz.setUint32(12 + i * 4, _sizes[i]);
    }

    final width = wide ? 8 : 4;
    final stco = ByteData(8 + runs.length * width)..setUint32(4, runs.length);
    var offset = dataStart;
    for (var i = 0; i < runs.length; i++) {
      wide ? stco.setU64(8 + i * 8, offset) : stco.setUint32(8 + i * 4, offset);
      offset += runs[i].length;
    }

    return _box('stbl', [
      _box('stsd', [_bytes(_one(boxes, 'stsd').data)]),
      _box('stts', [Uint8List.sublistView(stts)]),
      _box('stsc', [Uint8List.sublistView(stscBox)]),
      _box('stsz', [Uint8List.sublistView(stsz)]),
      _box(wide ? 'co64' : 'stco', [Uint8List.sublistView(stco)]),
      for (final box in boxes.where((b) => b.type == 'sgpd')) _box('sgpd', [_bytes(box.data)]),
    ]);
  }
}

/// A box: its type and its payload, after the header.
typedef _Box = ({String type, ByteData data});

/// The boxes [data] holds, in order.
List<_Box> _children(ByteData data) {
  final boxes = <_Box>[];
  var at = 0;
  while (at < data.lengthInBytes) {
    var size = data.getUint32(at);
    var header = 8;
    if (size == 1) {
      size = data.getU64(at + 8);
      header = 16;
    } else if (size == 0) {
      size = data.lengthInBytes - at;
    }
    if (size < header || at + size > data.lengthInBytes) throw const FormatException('box overruns its parent');
    boxes.add((type: _type(data, at + 4), data: ByteData.sublistView(data, at + header, at + size)));
    at += size;
  }
  return boxes;
}

_Box _one(List<_Box> boxes, String type) {
  final found = boxes.where((b) => b.type == type).toList();
  if (found.length != 1) throw FormatException('${found.length} $type boxes');
  return found.single;
}

/// [children] in a box of [type], each replaced by what [replace] answers,
/// or kept when it answers null, then [extra].
Uint8List _rebuild(String type, List<_Box> children, Uint8List? Function(_Box) replace, {List<Uint8List> extra = const []}) =>
  _box(type, [for (final child in children) replace(child) ?? _box(child.type, [_bytes(child.data)]), ...extra]);

/// A full box laid out as version and flags, creation and modification
/// times, [mid] bytes, a duration, and the rest (mvhd, tkhd, mdhd), with
/// [duration]. The times are 32-bit in version 0 and 64-bit in version 1,
/// which this switches to when [duration] needs it.
Uint8List _withDuration(_Box box, int mid, int duration) {
  final data = box.data;
  final version = data.getUint8(0);
  if (version > 1) throw FormatException('${box.type} version $version');
  final t = version == 1 ? 8 : 4;
  int time(int at) => t == 8 ? data.getU64(at) : data.getUint32(at);
  final midAt = 4 + 2 * t;
  final restAt = midAt + mid + t;
  final wide = version == 1 || duration > 0xffffffff;
  final w = wide ? 8 : 4;
  final head = ByteData(4 + 2 * w)..setUint32(0, (wide ? 1 << 24 : 0) | data.getUint32(0) & 0xffffff);
  final durationBytes = ByteData(w);
  if (wide) {
    head
      ..setU64(4, time(4))
      ..setU64(12, time(4 + t));
    durationBytes.setU64(0, duration);
  } else {
    head
      ..setUint32(4, time(4))
      ..setUint32(8, time(4 + t));
    durationBytes.setUint32(0, duration);
  }
  return _box(box.type, [
    Uint8List.sublistView(head),
    Uint8List.sublistView(data, midAt, midAt + mid),
    Uint8List.sublistView(durationBytes),
    Uint8List.sublistView(data, restAt),
  ]);
}

/// The edits of [elst], which play at normal speed.
List<_Edit> _editList(ByteData elst) {
  final version = elst.getUint8(0);
  if (version > 1) throw FormatException('elst version $version');
  final w = version == 1 ? 8 : 4;
  final edits = <_Edit>[];
  for (var i = 0, at = 8; i < elst.getUint32(4); i++, at += 2 * w + 4) {
    final edit = w == 8
      ? (duration: elst.getU64(at), start: elst.getI64(at + w))
      : (duration: elst.getUint32(at), start: elst.getInt32(at + w));
    if (edit.duration < 0 || edit.start < -1 || elst.getUint32(at + 2 * w) != 0x10000) throw const FormatException('unusual edit');
    edits.add(edit);
  }
  return edits;
}

Uint8List _elst(List<_Edit> edits) {
  final elst = ByteData(8 + edits.length * 20)
    ..setUint8(0, 1)
    ..setUint32(4, edits.length);
  for (final (i, edit) in edits.indexed) {
    elst
      ..setU64(8 + i * 20, edit.duration)
      ..setI64(16 + i * 20, edit.start)
      ..setUint32(24 + i * 20, 0x10000);
  }
  return _box('elst', [Uint8List.sublistView(elst)]);
}

/// What the stbl of [moov]'s only track holds.
List<_Box> _stblOf(List<_Box> moov) {
  final mdia = _children(_one(_children(_one(moov, 'trak').data), 'mdia').data);
  return _children(_one(_children(_one(mdia, 'minf').data), 'stbl').data);
}

/// A silent sample for the AAC of [stsd]'s [description]th entry.
Uint8List _silence(ByteData stsd, int description) {
  final entries = _children(ByteData.sublistView(stsd, 8));
  if (description > entries.length) throw FormatException('no sample description $description');
  // An audio sample entry's boxes come after its 28 bytes of fields
  // (ISO/IEC 14496-12, 12.2.3).
  final esds = _one(_children(ByteData.sublistView(entries[description - 1].data, 28)), 'esds').data;
  // AudioSpecificConfig (ISO/IEC 14496-3, 1.6.2.1): five bits of object type,
  // four of sampling frequency, four of channels.
  final config = _decoderConfig(esds);
  final object = config.getUint8(0) >> 3;
  final bits = config.getUint16(0);
  return switch ((object, bits >> 7 & 15, bits >> 3 & 15)) {
    // AAC-LC with its frequency in the table. As hls.js has them.
    (2, < 15, 1) => _hex('00c800802380'),
    (2, < 15, 2) => _hex('210049900219002380'),
    (_, final frequency, final channels) =>
      throw FormatException('a gap in AAC object $object, frequency $frequency, channels $channels'),
  };
}

/// The DecoderSpecificInfo of [esds] (ISO/IEC 14496-1, 7.2.6).
ByteData _decoderConfig(ByteData esds) {
  var at = 4;
  while (at < esds.lengthInBytes) {
    final tag = esds.getUint8(at++);
    var length = 0;
    int byte;
    do {
      byte = esds.getUint8(at++);
      length = length << 7 | byte & 0x7f;
    } while (byte & 0x80 != 0);
    switch (tag) {
      case 0x03: // ES_Descriptor, whose flags say which fields come first.
        final flags = esds.getUint8(at + 2);
        at += 3;
        if (flags & 0x80 != 0) at += 2;
        if (flags & 0x40 != 0) at += 1 + esds.getUint8(at);
        if (flags & 0x20 != 0) at += 2;
      case 0x04: // DecoderConfigDescriptor
        at += 13;
      case 0x05:
        return ByteData.sublistView(esds, at, at + length);
      default:
        at += length;
    }
  }
  throw const FormatException('no AAC configuration');
}

/// The duration of [mdhd]; 0 when it's unknown (all ones).
int _durationOf(ByteData mdhd) {
  if (mdhd.getUint8(0) == 1) return max(mdhd.getI64(24), 0);
  final duration = mdhd.getUint32(16);
  return duration == 0xffffffff ? 0 : duration;
}

/// The 32-bit field after a full box's two times: mvhd's and mdhd's
/// timescale, tkhd's track ID.
int _mid32(ByteData data) => data.getUint32(data.getUint8(0) == 1 ? 20 : 12);

Uint8List _box(String type, List<Uint8List> parts) {
  final length = parts.fold(8, (sum, part) => sum + part.length);
  final out = Uint8List(length);
  ByteData.sublistView(out).setUint32(0, length);
  out.setAll(4, type.codeUnits);
  var at = 8;
  for (final part in parts) {
    out.setAll(at, part);
    at += part.length;
  }
  return out;
}

Uint8List _bytes(ByteData data) => Uint8List.sublistView(data);

Uint8List _join(List<Uint8List> parts) => Uint8List.fromList([for (final part in parts) ...part]);

Uint8List _u16(int value) => Uint8List.sublistView(ByteData(2)..setUint16(0, value));

Uint8List _hex(String hex) => Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

Uint8List _u32(int value) => Uint8List.sublistView(ByteData(4)..setUint32(0, value));

/// A box's 64-bit fields, as two 32-bit halves: a browser's JavaScript build
/// has no 64-bit accessors (dart2js throws), and its ints are exact up to
/// 2^53, which no size, offset or time of an audio file comes near.
extension on ByteData {
  static const _half = 0x100000000;

  int getU64(int at) => getUint32(at) * _half + getUint32(at + 4);

  int getI64(int at) => getInt32(at) * _half + getUint32(at + 4);

  void setU64(int at, int value) {
    setUint32(at, value ~/ _half);
    setUint32(at + 4, value % _half);
  }

  void setI64(int at, int value) {
    // Dart's % is never negative, so what's left is the high half, a
    // negative value's too.
    final low = value % _half;
    setInt32(at, (value - low) ~/ _half);
    setUint32(at + 4, low);
  }
}

Uint8List _fourcc(String code) => Uint8List.fromList(code.codeUnits);

String _type(ByteData data, int at) => String.fromCharCodes([for (var i = 0; i < 4; i++) data.getUint8(at + i)]);

// Chapters.

/// A chapter as the file keeps it: from [start] for [duration], in
/// milliseconds, its title as [title] (Nero's chpl) and as [sample] (a
/// QuickTime text sample: length, UTF-8, an `encd` box saying so).
typedef _Mark = ({int start, int duration, Uint8List title, Uint8List sample});

/// A title longer than this is cut: Nero's chpl gives it a byte of length.
const _titleBytes = 255;

/// Of [chapters], the ones within [milliseconds] of audio, in order, one per
/// start, the first from the very start: a text track's samples follow one
/// another from zero, so there's no gap before the first.
List<_Mark> _marks(List<Chapter> chapters, int milliseconds) {
  final starts = <int, String>{};
  for (final c in [...chapters]..sort((a, b) => a.start.compareTo(b.start))) {
    final start = c.start.inMilliseconds;
    if (start < 0 || start >= milliseconds) continue;
    starts.putIfAbsent(starts.isEmpty ? 0 : start, () => c.title.trim());
  }
  final list = starts.entries.take(255).toList();
  final marks = <_Mark>[];
  for (final (i, MapEntry(key: start, value: title)) in list.indexed) {
    final bytes = _utf8Cut(title.isEmpty ? 'Chapter ${i + 1}' : title, _titleBytes);
    marks.add((
      start: start,
      duration: (i + 1 < list.length ? list[i + 1].key : milliseconds) - start,
      title: bytes,
      sample: _join([_u16(bytes.length), bytes, _box('encd', [_u32(0x100)])]),
    ));
  }
  return marks;
}

/// [text] as UTF-8, at most [limit] bytes, cut between characters.
Uint8List _utf8Cut(String text, int limit) {
  final bytes = utf8.encode(text);
  if (bytes.length <= limit) return bytes;
  var end = limit;
  while (end > 0 && bytes[end] & 0xc0 == 0x80) {
    end--;
  }
  return Uint8List.sublistView(bytes, 0, end);
}

/// Nero's chapter list, version 1: 100 ns starts and titles.
Uint8List _chpl(List<_Mark> marks) => _box('chpl', [
  _hex('0100000000000000'),
  Uint8List.fromList([marks.length]),
  for (final mark in marks) ...[
    Uint8List.sublistView(ByteData(8)..setU64(0, mark.start * 10000)),
    Uint8List.fromList([mark.title.length]),
    mark.title,
  ],
]);

/// [mvhd] with its next track ID [next].
Uint8List _withNextTrack(Uint8List mvhd, int next) {
  ByteData.sublistView(mvhd).setUint32(mvhd.length - 4, next);
  return mvhd;
}

/// The QuickTime chapter track: [marks] as a disabled text track [id], its
/// titles one chunk at [dataStart], as ffmpeg writes it.
Uint8List _chapterTrak(List<_Mark> marks, {required int id, required int movieDuration, required int milliseconds, required int dataStart, required bool wide}) {
  final tkhd = ByteData(84)
    // In the movie, not enabled: players don't show it as a track.
    ..setUint32(0, 2)
    ..setUint32(12, id)
    ..setUint32(20, min(movieDuration, 0xffffffff))
    ..setUint32(40, 0x00010000)
    ..setUint32(56, 0x00010000)
    ..setUint32(72, 0x40000000);
  final mdhd = ByteData(24)
    ..setUint32(12, 1000)
    ..setUint32(16, min(milliseconds, 0xffffffff))
    ..setUint16(20, 0x55c4 /* und */);
  final stts = ByteData(8 + marks.length * 8)..setUint32(4, marks.length);
  final stsz = ByteData(12 + marks.length * 4)..setUint32(8, marks.length);
  for (final (i, mark) in marks.indexed) {
    stts
      ..setUint32(8 + i * 8, 1)
      ..setUint32(12 + i * 8, mark.duration);
    stsz.setUint32(12 + i * 4, mark.sample.length);
  }
  final chunk = wide
    ? (ByteData(16)
        ..setUint32(4, 1)
        ..setU64(8, dataStart))
    : (ByteData(12)
        ..setUint32(4, 1)
        ..setUint32(8, dataStart));
  return _box('trak', [
    _box('tkhd', [Uint8List.sublistView(tkhd)]),
    _box('mdia', [
      _box('mdhd', [Uint8List.sublistView(mdhd)]),
      _box('hdlr', [_hex('0000000000000000746578740000000000000000000000005375627469746c6548616e646c657200')]),
      _box('minf', [
        _box('gmhd', [
          _box('gmin', [_hex('00000000004080008000800000000000')]),
          _box('text', [_hex('000100000000000000000000000000000001000000000000000000000000000040000000')]),
        ]),
        _box('dinf', [
          _box('dref', [_hex('00000000000000010000000c75726c2000000001')]),
        ]),
        _box('stbl', [
          _box('stsd', [_hex('00000000000000010000003b7465787400000000000000010000000100000000000000000000000000000000000000010000000000000000000d667461620001000100')]),
          _box('stts', [Uint8List.sublistView(stts)]),
          // One chunk, of every title, in the one sample description.
          _box('stsc', [_u32(0), _u32(1), _u32(1), _u32(marks.length), _u32(1)]),
          _box('stsz', [Uint8List.sublistView(stsz)]),
          _box(wide ? 'co64' : 'stco', [Uint8List.sublistView(chunk)]),
        ]),
      ]),
    ]),
  ]);
}
