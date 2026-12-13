// dart:io's files in a browser: an in-memory file system (package:file) under
// IOOverrides, so `File` and `Directory` work everywhere in the app, their
// synchronous calls too, and whatever changes is written to IndexedDB a
// moment later and read back at the next start.
//
// For the app's small files: settings, sessions, caches. Everything is in
// memory, so nothing large belongs here: downloads, and what's on its way to
// an upload, are the browser's own files (big_files.dart).
import 'dart:async';
import 'dart:io';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:file/file.dart' as f;
import 'package:file/memory.dart';
import 'package:web/web.dart' as web;

import 'big_files.dart';

/// Where files that needn't outlive the tab go: never written to IndexedDB.
const temporary = '/tmp';

/// Kept in memory only, like [temporary]: the log grows with every line.
const _unkept = [temporary, '/support/logs'];

const _store = 'files';
const _settle = Duration(milliseconds: 300);

final class BrowserFiles extends IOOverrides {
  BrowserFiles._(this._db, this._big);

  final web.IDBDatabase _db;

  /// The large files, which are the browser's own and never in memory.
  final BigFiles _big;
  late final MemoryFileSystem _fs = MemoryFileSystem(opHandle: _did);

  /// What IndexedDB has of each file: when it was last changed.
  final _kept = <String, DateTime>{};
  Timer? _settling;
  Future<void> _writing = Future.value();

  /// The files of the last visit, read from IndexedDB.
  static Future<BrowserFiles> open() async {
    final opening = web.window.indexedDB.open('listenjar-files', 1);
    opening.onupgradeneeded = ((web.Event _) {
      (opening.result as web.IDBDatabase).createObjectStore(_store);
    }).toJS;
    final files = BrowserFiles._(await _done<web.IDBDatabase>(opening), await BigFiles.open());
    await files._read();
    for (final dir in const ['/support', '/cache', '/documents', temporary]) {
      files._fs.directory(dir).createSync(recursive: true);
    }
    return files;
  }

  Future<void> _read() async {
    final store = _db.transaction(_store.toJS, 'readonly').objectStore(_store);
    final keys = _done<JSArray<JSString>>(store.getAllKeys());
    final values = await _done<JSArray<JSUint8Array>>(store.getAll());
    final paths = (await keys).toDart;
    for (final (i, bytes) in values.toDart.indexed) {
      final file = _fs.file(paths[i].toDart)
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes.toDart);
      _kept[file.path] = file.lastModifiedSync();
    }
  }

  void _did(String path, FileSystemOp op) {
    if (op == FileSystemOp.read || op == FileSystemOp.exists) return;
    _settling?.cancel();
    _settling = Timer(_settle, () => _writing = _writing.then((_) => _write()).catchError((Object _) {}));
  }

  /// Writes what changed since the last write, and removes what's gone.
  Future<void> _write() async {
    final now = <String, f.File>{
      for (final e in _fs.directory('/').listSync(recursive: true))
        if (e is f.File && !_unkept.any((dir) => e.path.startsWith('$dir/'))) e.path: e,
    };
    final changed = <String, Uint8List>{};
    for (final MapEntry(key: path, value: file) in now.entries) {
      final at = file.lastModifiedSync();
      if (_kept[path] == at) continue;
      changed[path] = file.readAsBytesSync();
      _kept[path] = at;
    }
    final gone = [for (final path in _kept.keys) if (!now.containsKey(path)) path];
    if (changed.isEmpty && gone.isEmpty) return;
    final transaction = _db.transaction(_store.toJS, 'readwrite');
    final store = transaction.objectStore(_store);
    for (final MapEntry(key: path, value: bytes) in changed.entries) {
      store.put(bytes.toJS, path.toJS);
    }
    for (final path in gone) {
      store.delete(path.toJS);
      _kept.remove(path);
    }
    final done = Completer<void>();
    transaction.oncomplete = ((web.Event _) => done.complete()).toJS;
    transaction.onerror = ((web.Event _) => done.completeError(StateError('IndexedDB refused the files'))).toJS;
    transaction.onabort = transaction.onerror;
    await done.future;
  }

  @override
  File createFile(String path) => isBig(path) ? _big.file(path) : _fs.file(path);
  @override
  Directory createDirectory(String path) => isBigFolder(path) ? _big.folder(_fs.directory(path)) : _fs.directory(path);
  @override
  Link createLink(String path) => _fs.link(path);
  @override
  Directory getCurrentDirectory() => _fs.currentDirectory;
  @override
  Directory getSystemTempDirectory() => _fs.directory(temporary);
  @override
  Future<FileStat> stat(String path) => _fs.stat(path);
  @override
  FileStat statSync(String path) => _fs.statSync(path);
  @override
  Future<bool> fseIdentical(String path1, String path2) => _fs.identical(path1, path2);
  @override
  bool fseIdenticalSync(String path1, String path2) => _fs.identicalSync(path1, path2);
  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) => _fs.type(path, followLinks: followLinks);
  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) => _fs.typeSync(path, followLinks: followLinks);
}

Future<T> _done<T extends JSAny?>(web.IDBRequest request) {
  final done = Completer<T>();
  request.onsuccess = ((web.Event _) => done.complete(request.result as T)).toJS;
  request.onerror = ((web.Event _) => done.completeError(StateError(request.error?.message ?? 'IndexedDB failed'))).toJS;
  return done.future;
}
