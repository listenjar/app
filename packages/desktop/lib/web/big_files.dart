// dart:io's files in a browser, for the large ones: a download, and what's
// on its way to an upload. They're in the browser's own file system for the
// page's origin (OPFS), never in memory: `File` under [bigFolders] is one of
// these, and `Directory` at one of them lists and deletes them (web/files.dart
// hands both out), so downloads.dart, transfer.dart, faststart.dart and
// uploads.dart write, read and tidy them as they do installed.
//
// What a page may do to such a file is less than dart:io's, and this is as
// much of it as the app uses; the rest throws NoSuchMethodError:
//
// - Nothing is synchronous, but whether a file is there and how long it is,
//   which are kept here from the start ([BigFiles.open]) and as they change.
// - A file that's deleted or replaced while it's written to is let go of
//   first, which a browser insists on; what's written to it after that goes
//   nowhere, as with a file unlinked under dart:io.
// - A file opened for writing is written to a copy the browser swaps in
//   when it's closed. Until then a read sees what was there before, and a
//   tab that closes loses what wasn't swapped in; [RandomAccessFile.flush]
//   swaps once enough has gathered, so a long download that's cut short
//   keeps most of itself (transfer.dart checks each range it has against
//   its journal, and fetches again what's missing).
import 'dart:async';
import 'dart:io';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Where the large files are: episodes kept to play offline (downloads.dart)
/// and the parts of what's still downloading, for them or for an upload
/// (transfer.dart's Journal).
const bigFolders = ['/support/episodes/', '/support/offline/downloads/', '/support/downloads/'];

bool isBig(String path) => bigFolders.any(path.startsWith);

/// Whether the folder at [path] is one of [bigFolders].
bool isBigFolder(String path) => bigFolders.contains('$path/');

/// Under this in the origin's file system, by their paths.
const _top = 'files';

/// A read or a write at a time.
const _chunk = 1 << 20;

/// What's written before the browser swaps it in, at least.
const _swapEvery = 32 << 20;

extension on web.FileSystemFileHandle {
  /// Renames it, into another folder too.
  external JSPromise<JSAny?> move(web.FileSystemDirectoryHandle to, String name);
}

extension on web.FileSystemDirectoryHandle {
  external _Entries values();
}

extension type _Entries._(JSObject _) implements JSObject {
  external JSPromise<_Entry> next();
}

extension type _Entry._(JSObject _) implements JSObject {
  external bool get done;
  external web.FileSystemHandle? get value;
}

BigFiles? _files;

/// What a browser's player plays of the file at [path]: the file itself, read
/// by the browser as it's played, with nothing copied.
Future<web.Blob> bigBlob(String path) async {
  final files = _files;
  if (files == null || !isBig(path)) throw PathNotFoundException(path, const OSError('Not one of the browser’s files'));
  return (await files._handle(path)).getFile().toDart;
}

final class BigFiles {
  BigFiles._(this._root);

  /// Null in a browser that gives the page no files (some private windows).
  final web.FileSystemDirectoryHandle? _root;
  final _folders = <String, Future<web.FileSystemDirectoryHandle>>{};

  /// Every file's length.
  final _sizes = <String, int>{};

  /// The files being written to.
  final _written = <String, Set<_BigRaf>>{};

  /// Lets go of [path] wherever it's written to: a browser won't delete or
  /// replace a file that is.
  Future<void> _release(String path) async {
    for (final raf in [...?_written.remove(path)]) {
      await raf._abandon();
    }
  }
  bool _asked = false;

  /// Finds what the last visit left.
  static Future<BigFiles> open() async {
    web.FileSystemDirectoryHandle? root;
    try {
      final origin = await web.window.navigator.storage.getDirectory().toDart;
      root = await origin.getDirectoryHandle(_top, web.FileSystemGetDirectoryOptions(create: true)).toDart;
    } catch (_) {
      // Nothing downloads here; the rest of the app runs.
    }
    final files = _files = BigFiles._(root);
    if (root != null) await files._walk(root, '');
    return files;
  }

  Future<void> _walk(web.FileSystemDirectoryHandle folder, String path) async {
    final entries = folder.values();
    while (true) {
      final entry = await entries.next().toDart;
      final handle = entry.value;
      if (entry.done || handle == null) return;
      final at = '$path/${handle.name}';
      if (handle.kind == 'directory') {
        await _walk(handle as web.FileSystemDirectoryHandle, at);
      } else {
        _sizes[at] = (await (handle as web.FileSystemFileHandle).getFile().toDart).size;
      }
    }
  }

  File file(String path) => _BigFile(this, path);

  /// The folder of large files that [made], in memory, says is there.
  Directory folder(Directory made) => _BigFolder(this, made);

  Future<web.FileSystemDirectoryHandle> _folder(String path) {
    final root = _root;
    if (root == null) throw FileSystemException('This browser gives the app no room for files', path);
    if (path.isEmpty) return Future.value(root);
    return _folders[path] ??= () async {
      final slash = path.lastIndexOf('/');
      final parent = await _folder(path.substring(0, slash));
      return parent.getDirectoryHandle(path.substring(slash + 1), web.FileSystemGetDirectoryOptions(create: true)).toDart;
    }();
  }

  Future<web.FileSystemFileHandle> _handle(String path, {bool create = false}) async {
    if (!create && !_sizes.containsKey(path)) throw PathNotFoundException(path, const OSError('No such file', 2));
    final slash = path.lastIndexOf('/');
    final folder = await _folder(path.substring(0, slash));
    final handle = await _js(path, folder.getFileHandle(path.substring(slash + 1), web.FileSystemGetFileOptions(create: create)).toDart);
    if (create && !_sizes.containsKey(path)) {
      _sizes[path] = 0;
      // Asked once to keep what's downloaded when the disk fills: without it
      // a browser may clear the origin's files as it does a cache.
      if (!_asked) {
        _asked = true;
        web.window.navigator.storage.persist().toDart.ignore();
      }
    }
    return handle;
  }
}

/// [doing], with what the browser throws said as dart:io says it.
Future<T> _js<T>(String path, Future<T> doing) async {
  try {
    return await doing;
  } on FileSystemException {
    rethrow;
  } catch (e) {
    final said = '$e';
    if (said.contains('NotFoundError')) throw PathNotFoundException(path, const OSError('No such file', 2));
    throw FileSystemException(said.contains('QuotaExceededError') ? 'The browser has no room left for it' : said, path);
  }
}

final class _BigFile implements File {
  _BigFile(this._files, this.path);

  final BigFiles _files;
  @override
  final String path;

  @override
  File get absolute => this;
  @override
  bool get isAbsolute => true;
  @override
  Uri get uri => Uri.file(path, windows: false);
  @override
  Directory get parent => Directory(path.substring(0, path.lastIndexOf('/')));

  @override
  bool existsSync() => _files._sizes.containsKey(path);
  @override
  Future<bool> exists() async => existsSync();
  @override
  int lengthSync() => _files._sizes[path] ?? (throw PathNotFoundException(path, const OSError('No such file', 2)));
  @override
  Future<int> length() async => lengthSync();

  Future<web.File> _file() async => _js(path, (await _files._handle(path)).getFile().toDart);

  /// When it was last swapped in.
  @override
  Future<DateTime> lastModified() async => DateTime.fromMillisecondsSinceEpoch((await _file()).lastModified);

  @override
  Future<FileStat> stat() async {
    try {
      final file = await _file();
      return _BigStat(FileSystemEntityType.file, DateTime.fromMillisecondsSinceEpoch(file.lastModified), file.size);
    } on PathNotFoundException {
      return _BigStat(FileSystemEntityType.notFound, DateTime.fromMillisecondsSinceEpoch(0), -1);
    }
  }

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    await _files._handle(path, create: true);
    return this;
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    if (!existsSync()) throw PathNotFoundException(path, const OSError('No such file', 2));
    final slash = path.lastIndexOf('/');
    final folder = await _files._folder(path.substring(0, slash));
    _files._sizes.remove(path);
    await _files._release(path);
    await _js(path, folder.removeEntry(path.substring(slash + 1)).toDart);
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    if (!isBig(newPath)) throw FileSystemException('Only among the browser’s large files', newPath);
    final handle = await _files._handle(path);
    final to = _BigFile(_files, newPath);
    if (to.existsSync()) await to.delete();
    final slash = newPath.lastIndexOf('/');
    final folder = await _files._folder(newPath.substring(0, slash));
    final length = _files._sizes[path]!;
    // Moved while it's written to, the writing would go on to a file that's
    // no longer there.
    await _files._release(path);
    await _js(path, handle.move(folder, newPath.substring(slash + 1)).toDart);
    _files._sizes
      ..remove(path)
      ..[newPath] = length;
    return to;
  }

  @override
  Future<RandomAccessFile> open({FileMode mode = FileMode.read}) async {
    final reads = mode == FileMode.read;
    final handle = await _files._handle(path, create: !reads);
    final was = await _js(path, handle.getFile().toDart);
    final keeps = mode == FileMode.append || mode == FileMode.writeOnlyAppend;
    final out = reads ? null : await _js(path, handle.createWritable(web.FileSystemCreateWritableOptions(keepExistingData: keeps)).toDart);
    final length = reads || keeps ? was.size : 0;
    final raf = _BigRaf(this, handle, was, out, length, keeps ? length : 0);
    if (out != null) _files._written.putIfAbsent(path, () => {}).add(raf);
    return raf;
  }

  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    final blob = await bigBlob(path);
    final until = min(end ?? blob.size, blob.size);
    for (var at = start ?? 0; at < until; at += _chunk) {
      yield await _bytes(path, blob, at, min(at + _chunk, until));
    }
  }

  @override
  String toString() => "File: '$path'";

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// What a browser says of a file: its length, and when it last changed.
final class _BigStat implements FileStat {
  _BigStat(this.type, this.modified, this.size);

  @override
  final FileSystemEntityType type;
  @override
  final DateTime modified;
  @override
  final int size;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One of [bigFolders]: it has large files in it, and no folders.
final class _BigFolder implements Directory {
  _BigFolder(this._files, this._made);

  final BigFiles _files;

  /// The folder in memory, beside the small files: only that it was made.
  final Directory _made;

  List<File> get _inside => [
    for (final file in _files._sizes.keys)
      if (file.startsWith('$path/')) _files.file(file),
  ];

  @override
  String get path => _made.path;
  @override
  Directory get absolute => this;
  @override
  bool get isAbsolute => true;
  @override
  Uri get uri => Uri.directory(path, windows: false);
  @override
  Directory get parent => Directory(path.substring(0, path.lastIndexOf('/')));

  @override
  bool existsSync() => _made.existsSync() || _inside.isNotEmpty;
  @override
  Future<bool> exists() async => existsSync();

  @override
  Future<Directory> create({bool recursive = false}) async {
    await _made.create(recursive: recursive);
    return this;
  }

  @override
  Stream<FileSystemEntity> list({bool recursive = false, bool followLinks = true}) async* {
    if (!existsSync()) throw PathNotFoundException(path, const OSError('No such directory', 2));
    // As it was when asked: what's listed may be deleted on the way.
    for (final file in _inside) {
      yield file;
    }
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) async {
    final inside = _inside;
    if (inside.isNotEmpty && !recursive) throw FileSystemException('Directory not empty', path);
    for (final file in inside) {
      await file.delete();
    }
    if (inside.isEmpty || await _made.exists()) await _made.delete(recursive: recursive);
    return this;
  }

  @override
  String toString() => "Directory: '$path'";

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<Uint8List> _bytes(String path, web.Blob blob, int start, int end) async =>
  (await _js(path, blob.slice(start, end).arrayBuffer().toDart)).toDart.asUint8List();

final class _BigRaf implements RandomAccessFile {
  _BigRaf(this._file, this._handle, this._swapped, this._out, this._length, this._at);

  final _BigFile _file;
  final web.FileSystemFileHandle _handle;

  /// The file as it was last swapped in: what a read sees.
  web.Blob _swapped;

  /// Null when it's only read.
  web.FileSystemWritableFileStream? _out;
  int _length;
  int _at;

  /// Written since the last swap.
  int _unswapped = 0;

  /// Writes that follow one another, gathered into one: a page's write is a
  /// promise each, and faststart.dart makes thousands of small ones.
  final _gathered = BytesBuilder();
  int _gatheredAt = 0;

  /// Its file was deleted or replaced under it: nothing more is written.
  bool _abandoned = false;

  Future<void> _abandon() async {
    _abandoned = true;
    _gathered.clear();
    final out = _out;
    _out = null;
    await out?.abort().toDart.then<void>((_) {}, onError: (Object _) {});
  }

  @override
  String get path => _file.path;

  web.FileSystemWritableFileStream get _writing =>
    _out ?? (throw FileSystemException('It was opened to be read, or is closed', path));

  Future<void> _write() async {
    if (_gathered.isEmpty || _abandoned) return;
    final at = _gatheredAt;
    final bytes = _gathered.takeBytes();
    try {
      await _js(path, _writing.write(web.WriteParams(type: 'write', position: at, data: bytes.toJS)).toDart);
    } on FileSystemException {
      // Abandoned while this was on its way.
      if (_abandoned) return;
      rethrow;
    }
    _unswapped += bytes.length;
  }

  /// Closes the copy that's written to, which is when the browser makes it
  /// the file.
  Future<void> _swap() async {
    await _js(path, _writing.close().toDart);
    _out = null;
    final swapped = await _js(path, _handle.getFile().toDart);
    // Deleted while that was on its way.
    if (_abandoned) return;
    _swapped = swapped;
    _file._files._sizes[path] = swapped.size;
    _unswapped = 0;
  }

  @override
  Future<RandomAccessFile> writeFrom(List<int> buffer, [int start = 0, int? end]) async {
    if (_abandoned) return this;
    _writing;
    if (_gathered.isNotEmpty && _gatheredAt + _gathered.length != _at) await _write();
    if (_gathered.isEmpty) _gatheredAt = _at;
    // Copied: the caller may fill its buffer again.
    _gathered.add(buffer is Uint8List ? Uint8List.sublistView(buffer, start, end) : buffer.sublist(start, end));
    _at += (end ?? buffer.length) - start;
    _length = max(_length, _at);
    if (_gathered.length >= _chunk) await _write();
    return this;
  }

  @override
  Future<RandomAccessFile> truncate(int length) async {
    if (_abandoned) return this;
    await _write();
    await _js(path, _writing.truncate(length).toDart);
    _length = length;
    return this;
  }

  /// Swaps in what's written once it's a good part of the file: the browser
  /// copies the whole file to go on writing, so not for every megabyte.
  @override
  Future<RandomAccessFile> flush() async {
    await _write();
    if (_abandoned || _unswapped < max(_swapEvery, _length ~/ 4)) return this;
    await _swap();
    final out = await _js(path, _handle.createWritable(web.FileSystemCreateWritableOptions(keepExistingData: true)).toDart);
    // Deleted while that was on its way.
    if (_abandoned) {
      out.abort().toDart.ignore();
    } else {
      _out = out;
    }
    return this;
  }

  @override
  Future<Uint8List> read(int count) async {
    final end = min(_at + count, _swapped.size);
    if (end <= _at) return Uint8List(0);
    final bytes = await _bytes(path, _swapped, _at, end);
    _at = end;
    return bytes;
  }

  @override
  Future<int> readInto(List<int> buffer, [int start = 0, int? end]) async {
    final bytes = await read((end ?? buffer.length) - start);
    buffer.setRange(start, start + bytes.length, bytes);
    return bytes.length;
  }

  @override
  Future<RandomAccessFile> setPosition(int position) async {
    _at = position;
    return this;
  }

  @override
  Future<int> position() async => _at;

  @override
  Future<int> length() async => _out == null ? _swapped.size : _length;

  @override
  Future<void> close() async {
    if (_out == null) return;
    try {
      await _write();
      if (!_abandoned) await _swap();
    } on FileSystemException {
      if (!_abandoned) rethrow;
    } finally {
      _file._files._written[path]?.remove(this);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
