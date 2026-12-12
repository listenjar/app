// Downloads on an SD card, where a phone has one (Android): the listener
// picks it in Settings → Storage. Downloads still arrive in the app's support
// directory, as everywhere (downloads.dart); [settleDownloads] then carries
// each finished one to the app's own folder on the card, the only code that
// writes there, and back when the listener picks the phone again. A download
// is wherever it's found, the card first ([Library.stored]), and its path in
// the library is the same in both places: a move cut short by a quit, a full
// card or a card pulled out goes on the next time, and loses nothing.
//
// A card that's out keeps its downloads ([Library.cardAway]): they stream
// until it's back, and new ones stay on the phone until then. What's on the
// card and no longer in the library is deleted when the card is next in. No
// widgets here.
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path_provider/path_provider.dart';

import 'library.dart';
import 'log.dart';

final _log = Logger('card');

/// Where downloads are, under the support directory and under the card's.
const _folder = 'episodes';

/// Ends the name of a copy that isn't whole yet.
const _moving = '.moving';

/// "No space left on device", which Android and Linux say alike.
const _noSpace = 28;

/// The app's own folder on the SD card in the phone, which needs no
/// permission and goes with the app when it's uninstalled; null with no card
/// in, and on every system but Android. Android lists the phone's own shared
/// storage first, and leaves out a card that's out.
Future<Directory?> cardDirectory() async {
  if (kIsWeb) return null;
  try {
    final all = await getExternalStorageDirectories();
    return all != null && all.length > 1 ? all[1] : null;
  } on UnsupportedError {
    return null;
  }
}

Future<void>? _settling;
var _settleAgain = false;

/// Moves finished downloads to where the listener keeps them, one run at a
/// time: to the SD card, or back to the phone. Run at the start, when the
/// app comes to the front (a card may have gone in or out), once a download
/// finishes, and when the listener picks the other place.
Future<void> settleDownloads(Library library) async {
  if (_settling case final running?) {
    _settleAgain = true;
    return running;
  }
  final pass = () async {
    do {
      _settleAgain = false;
      try {
        await _settle(library);
      } catch (e, stack) {
        _log.warning('Moving downloads failed', e, stack);
      }
    } while (_settleAgain);
  }();
  _settling = pass;
  try {
    await pass;
  } finally {
    _settling = null;
  }
}

Future<void> _settle(Library library) async {
  await library.lookForCard();
  final card = library.card;
  if (card == null) return;
  final toCard = library.downloadsOnCard;
  final (from, to) = toCard ? (library.directory, card) : (card, library.directory);
  // The player has the playing one's file open: it moves once another plays.
  final playing = switch (library.nowPlaying) {
    final id? => switch (library.episode(id)) {
      final episode? => library.downloadPaths(episode),
      null => const <String>{},
    },
    null => const <String>{},
  };
  var waiting = false;
  var moved = 0;
  for (final path in library.downloadedPaths()) {
    final file = File('${from.path}/$path');
    if (!await file.exists()) continue;
    if (playing.contains(path)) {
      waiting = true;
      continue;
    }
    try {
      await _move(file, File('${to.path}/$path'));
      moved++;
    } on FileSystemException catch (e) {
      final full = e.osError?.errorCode == _noSpace;
      _log.warning('Couldn’t move $path ${toCard ? 'to the SD card' : 'off the SD card'}${full ? ': no room' : ''}', e);
      library.cardFull = toCard && full;
      return;
    }
  }
  if (moved > 0) _log.info('Moved $moved ${moved == 1 ? 'file' : 'files'} ${toCard ? 'to' : 'off'} the SD card');
  library.cardFull = false;
  if (!toCard && !waiting) library.cardEmptied();
  await _sweep(library, card);
}

/// Copies [from] whole to [to], and only then deletes it: a copy cut short
/// is under another name, which the next run writes over.
Future<void> _move(File from, File to) async {
  await to.parent.create(recursive: true);
  final copy = File('${to.path}$_moving');
  try {
    await from.copy(copy.path);
    await copy.rename(to.path);
  } on FileSystemException {
    try {
      await copy.delete();
    } on FileSystemException {
      // Never made, or the card is out.
    }
    rethrow;
  }
  await from.delete();
}

/// Deletes what's on the card and not in the library: downloads deleted
/// while the card was out, and copies cut short.
Future<void> _sweep(Library library, Directory card) async {
  final folder = Directory('${card.path}/$_folder');
  if (!await folder.exists()) return;
  final there = [await for (final entity in folder.list(followLinks: false)) if (entity is File) entity];
  // Listed first, then read and deleted in one turn: a download renamed or
  // added meanwhile is in neither list or in the library's.
  final kept = library.downloadedPaths();
  for (final file in there) {
    if (kept.contains('$_folder/${file.uri.pathSegments.last}')) continue;
    try {
      file.deleteSync();
      _log.info('Deleted ${file.uri.pathSegments.last} from the SD card: no download is it');
    } on FileSystemException {
      // Gone already.
    }
  }
}
