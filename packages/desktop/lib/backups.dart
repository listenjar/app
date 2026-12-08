// What the app can fetch again stays out of the system's backups: iCloud's on
// iOS, Time Machine's on macOS. Partial downloads, on their way to the
// listener's Cloud or to play offline, sit in the system's caches ([scratch]),
// which no backup takes; the system may empty them while the app isn't
// running, and the download starts over then. Audio and video downloaded to
// play offline, the logs and YouTube.js's updates are marked ([unbacked]): the
// folder and each file in it, as Apple asks, not the folder alone. The library
// and what's still to upload from this device go into backups. Android's are
// kept out by its manifest's backup rules (res/xml), Windows and Linux have no
// backups of the app's own; a browser's files never leave it
// (backups_web.dart).
//
// Each start, the log says how much each part of the app's files takes and
// how much of it backups get ([logSpace]).
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path_provider/path_provider.dart';

import 'log.dart';

final _log = Logger('backups');

bool get _apple => Platform.isIOS || Platform.isMacOS;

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
final _copyProperty = _cf.lookupFunction<
  Uint8 Function(_Ref, _Ref, Pointer<_Ref>, Pointer<_Ref>),
  int Function(_Ref, _Ref, Pointer<_Ref>, Pointer<_Ref>)
>('CFURLCopyResourcePropertyForKey');
final _release = _cf.lookupFunction<Void Function(_Ref), void Function(_Ref)>('CFRelease');
_Ref _constant(String name) => _cf.lookup<_Ref>(name).value;

/// Creates [directory] if it isn't there, and keeps it and everything in it
/// out of the system's backups. Run again once files are added.
Future<Directory> unbacked(Directory directory) async {
  await directory.create(recursive: true);
  if (!_apple) return directory;
  _exclude(directory.path, folder: true);
  await for (final entity in directory.list(recursive: true, followLinks: false)) {
    _exclude(entity.path, folder: entity is Directory);
  }
  return directory;
}

/// Keeps the file at [path], just made in a folder [unbacked] marked, out of
/// the system's backups too.
void unbackedFile(String path) {
  if (_apple) _exclude(path, folder: false);
}

/// The folder for the partial downloads [name] stands for: in the system's
/// caches, which no backup takes, and [old], where they were before, goes.
/// Elsewhere [old] itself, marked.
Future<Directory> scratch(Directory old, String name) async {
  if (!_apple) return unbacked(old);
  final directory = await Directory('${(await getApplicationCacheDirectory()).path}/$name').create(recursive: true);
  try {
    if (await old.exists()) await old.delete(recursive: true);
  } on FileSystemException catch (e) {
    _log.warning('Couldn’t delete ${old.path}', e);
  }
  return directory;
}

void _exclude(String path, {required bool folder}) => _withUrl(path, folder, (url) {
  final done = _setProperty(url, _constant('kCFURLIsExcludedFromBackupKey'), _constant('kCFBooleanTrue'), nullptr);
  if (done == 0) _log.warning('Couldn’t keep $path out of backups');
});

/// Whether [path] itself carries the mark.
bool _excluded(String path, {required bool folder}) =>
  _withUrl(path, folder, (url) => using((arena) {
    final value = arena<_Ref>()..value = nullptr;
    if (_copyProperty(url, _constant('kCFURLIsExcludedFromBackupKey'), value, nullptr) == 0) return false;
    if (value.value == nullptr) return false;
    final yes = value.value == _constant('kCFBooleanTrue');
    _release(value.value);
    return yes;
  })) ??
  false;

T? _withUrl<T>(String path, bool folder, T Function(_Ref url) use) => using((arena) {
  final bytes = utf8.encode(path);
  final buffer = arena<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, bytes);
  final url = _urlFromPath(nullptr, buffer, bytes.length, folder ? 1 : 0);
  if (url == nullptr) {
    _log.warning('No URL for $path');
    return null;
  }
  try {
    return use(url);
  } finally {
    _release(url);
  }
});

/// Logs how much each part of the app's files takes and how much of it
/// backups get: of the system's caches and temporary files nothing, of a
/// marked file, or one in a marked folder, nothing.
Future<void> logSpace() async {
  if (!_apple) return;
  try {
    // The app's own: in the sandbox, Library's parent.
    final home = (await getLibraryDirectory()).parent.path;
    final support = (await getApplicationSupportDirectory()).path;
    final lines = await Isolate.run(() => _space(home, support)).timeout(const Duration(minutes: 1));
    lines.forEach(_log.info);
  } catch (e, stack) {
    _log.warning('Couldn’t measure the app’s files', e, stack);
  }
}

typedef _Part = ({int bytes, int files, int backedUp});

List<String> _space(String home, String support) {
  String? under(String path, String root) => path.startsWith('$root/') ? path.substring(root.length + 1) : null;
  // A part is a folder of the app's own, or one the system makes.
  String partOf(String path) {
    if (under(path, support) case final rest?) return '${under(support, home) ?? support}/${rest.split('/').first}';
    final names = (under(path, home) ?? path).split('/');
    return names.length > 2 && (names.first == 'Library' || names.first == 'Documents') ? '${names[0]}/${names[1]}' : names.first;
  }

  final marked = <String, bool>{};
  bool backedUp(String file) {
    final rest = under(file, home) ?? file;
    if (rest.startsWith('Library/Caches/') || rest.startsWith('tmp/')) return false;
    if (_excluded(file, folder: false)) return false;
    for (var at = file.lastIndexOf('/'); at > home.length; at = file.lastIndexOf('/', at - 1)) {
      final folder = file.substring(0, at);
      if (marked[folder] ??= _excluded(folder, folder: true)) return false;
    }
    return true;
  }

  final parts = <String, _Part>{};
  final files = <(int, String, bool)>[];
  void walk(Directory directory) {
    final List<FileSystemEntity> entries;
    try {
      entries = directory.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entry in entries) {
      if (entry is Directory) {
        walk(entry);
      } else if (entry is File) {
        final int bytes;
        try {
          bytes = entry.lengthSync();
        } on FileSystemException {
          continue;
        }
        final backed = backedUp(entry.path);
        final part = partOf(entry.path);
        final was = parts[part] ?? (bytes: 0, files: 0, backedUp: 0);
        parts[part] = (bytes: was.bytes + bytes, files: was.files + 1, backedUp: was.backedUp + (backed ? bytes : 0));
        files.add((bytes, under(entry.path, home) ?? entry.path, backed));
      }
    }
  }

  walk(Directory(home));
  String mb(int bytes) => '${(bytes / 1e6).toStringAsFixed(1)} MB';
  final total = files.fold(0, (sum, f) => sum + f.$1);
  final backed = files.fold(0, (sum, f) => sum + (f.$3 ? f.$1 : 0));
  files.sort((a, b) => b.$1.compareTo(a.$1));
  return [
    'The app’s files: ${mb(total)} in ${files.length}, ${mb(backed)} of it backed up',
    for (final MapEntry(key: name, value: p) in parts.entries.toList()..sort((a, b) => b.value.bytes.compareTo(a.value.bytes)))
      if (p.bytes > 0)
        '  $name: ${mb(p.bytes)} in ${p.files}, ${p.backedUp == 0 ? 'none' : p.backedUp == p.bytes ? 'all' : mb(p.backedUp)} backed up',
    for (final (bytes, path, backed) in files.take(5)) '  biggest: $path, ${mb(bytes)}, ${backed ? '' : 'not '}backed up',
  ];
}
