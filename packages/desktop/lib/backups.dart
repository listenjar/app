// What the app can fetch again stays out of the system's backups: iCloud's on
// iOS, Time Machine's on macOS. Audio and video, downloaded to play offline or
// on their way to the listener's Cloud, the logs and YouTube.js's updates; the
// library and what's still to upload from this device go into backups.
// Android's are kept out by its manifest's backup rules (res/xml), Windows and
// Linux have no backups of the app's own; a browser's files never leave it
// (backups_web.dart).
//
// The mark is on the folder, and holds for everything in it from then on, even
// what is moved in, as long as the folder itself isn't deleted.
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'log.dart';

final _log = Logger('backups');

typedef _Ref = Pointer<Void>;

final _cf = DynamicLibrary.process();
final _urlFromPath = _cf.lookupFunction<
  _Ref Function(_Ref, Pointer<Uint8>, Long, Uint8),
  _Ref Function(_Ref, Pointer<Uint8>, int, int)
>('CFURLCreateFromFileSystemRepresentation');
final _setProperty = _cf.lookupFunction<
  Uint8 Function(_Ref, _Ref, _Ref, Pointer<_Ref>),
  int Function(_Ref, _Ref, _Ref, Pointer<_Ref>)
>('CFURLSetResourcePropertyForKey');
final _release = _cf.lookupFunction<Void Function(_Ref), void Function(_Ref)>('CFRelease');
_Ref _constant(String name) => _cf.lookup<_Ref>(name).value;

/// Creates [directory] if it isn't there, and keeps it, and whatever it ever
/// holds, out of the system's backups.
Future<Directory> unbacked(Directory directory) async {
  await directory.create(recursive: true);
  if (Platform.isIOS || Platform.isMacOS) _exclude(directory.path);
  return directory;
}

void _exclude(String path) => using((arena) {
  final bytes = utf8.encode(path);
  final buffer = arena<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, bytes);
  final url = _urlFromPath(nullptr, buffer, bytes.length, 1);
  if (url == nullptr) {
    _log.warning('No URL for $path');
    return;
  }
  try {
    final done = _setProperty(url, _constant('kCFURLIsExcludedFromBackupKey'), _constant('kCFBooleanTrue'), nullptr);
    if (done == 0) _log.warning('Couldn’t keep $path out of backups');
  } finally {
    _release(url);
  }
});
