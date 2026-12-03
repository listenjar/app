// SQLite's files in a browser, in the origin's file system (OPFS): each
// database whole in memory, where queries run synchronously on the page's
// thread, and each change written there too, in order, by a worker
// (web/sqlite_opfs.js), since only a worker may hold OPFS's synchronous
// handles. A tab that closes loses what hadn't reached the worker yet, never
// more: SQLite's journal goes there before the database does.
//
// One tab at a time: the worker's handles lock the files, so a second tab
// can't open them ([OpfsFileSystem.open] answers null) until the first lets
// go, which it does when the second asks ([takeOver]), and reloads, to find
// the second has them.
import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:logging/logging.dart';
import 'package:sqlite3/wasm.dart';
import 'package:web/web.dart' as web;

import 'assets.dart';

final _log = Logger('opfs');

/// Where tabs ask each other for the files.
final _tabs = web.BroadcastChannel('listenjar-databases');

extension type _Message._(JSObject _) implements JSObject {
  external factory _Message({String op, int id, String path, int at, JSUint8Array data, int size});
}

extension on JSUint8Array {
  external JSArrayBuffer get buffer;
}

extension type _Answer._(JSObject _) implements JSObject {
  external int? get id;
  external bool? get busy;
  external String? get failed;
  external JSArray<_File>? get files;
}

extension type _File._(JSObject _) implements JSObject {
  external String get path;
  external JSUint8Array get data;
}

final class OpfsFileSystem extends BaseVirtualFileSystem {
  OpfsFileSystem._(this._worker) : super(name: 'opfs') {
    _worker.onmessage = ((web.MessageEvent event) {
      final answer = event.data as _Answer;
      if (answer.failed case final failed?) _log.severe('OPFS: $failed');
      if (answer.id case final id?) _waiting.remove(id)?.complete(answer);
    }).toJS;
  }

  final web.Worker _worker;
  final _memory = InMemoryFileSystem();

  /// Files SQLite deletes once it's done with them: never written.
  final _memoryOnly = <String>{};

  final _waiting = <int, Completer<_Answer>>{};
  var _asked = 0;

  /// The databases' files, loaded, with this tab holding them; null when
  /// another tab does. Throws when the browser has no OPFS for the page.
  static Future<OpfsFileSystem?> open() async {
    final fs = OpfsFileSystem._(web.Worker(assetUrl('sqlite_opfs.js').toString().toJS));
    final answer = await fs._ask('open');
    if (answer.busy ?? false) {
      fs._worker.terminate();
      return null;
    }
    if (answer.failed case final failed?) {
      fs._worker.terminate();
      throw StateError('OPFS: $failed');
    }
    for (final file in answer.files!.toDart) {
      final opened = fs._memory.xOpen(Sqlite3Filename(file.path), SqlFlag.SQLITE_OPEN_CREATE | SqlFlag.SQLITE_OPEN_READWRITE);
      opened.file
        ..xWrite(file.data.toDart, 0)
        ..xClose();
    }
    // Another tab wants the files: they go to it, written whole, and this
    // one reloads, to find that tab has them.
    _tabs.onmessage = ((web.MessageEvent event) {
      if (event.data.dartify() != _takeOver) return;
      unawaited(
        fs._ask('close').then((_) {
          _tabs.postMessage(_letGo.toJS);
          web.window.location.reload();
        }),
      );
    }).toJS;
    return fs;
  }

  Future<_Answer> _ask(String op) {
    final id = ++_asked;
    final answer = _waiting[id] = Completer();
    _worker.postMessage(_Message(op: op, id: id));
    return answer.future;
  }

  void _send(_Message message, [JSUint8Array? data]) =>
      _worker.postMessage(message, <JSObject>[if (data != null) data.buffer].toJS);

  void _write(String path, Uint8List bytes, int at) {
    // A copy of its own, since what SQLite hands over is its memory's and
    // the copy goes to the worker whole.
    final data = Uint8List.fromList(bytes).toJS;
    _send(_Message(op: 'write', path: path, at: at, data: data), data);
  }

  @override
  int xAccess(String path, int flags) => _memory.xAccess(path, flags);

  @override
  void xDelete(String path, int syncDir) {
    _memory.xDelete(path, syncDir);
    if (!_memoryOnly.remove(path)) _send(_Message(op: 'delete', path: path));
  }

  @override
  String xFullPathName(String path) => _memory.xFullPathName(path);

  @override
  XOpenResult xOpen(Sqlite3Filename path, int flags) {
    final name = path.path ?? '/temp-${random.nextInt(1 << 32)}';
    final existed = _memory.xAccess(name, 0) != 0;
    final opened = _memory.xOpen(Sqlite3Filename(name), flags);
    if (!existed && flags & SqlFlag.SQLITE_OPEN_DELETEONCLOSE != 0) _memoryOnly.add(name);
    return (outFlags: 0, file: _OpfsFile(this, opened.file, name));
  }

  @override
  void xSleep(Duration duration) {}
}

/// What a tab asks the one with the files, and that one answers once they're
/// written whole and let go of.
const _takeOver = 'take over';
const _letGo = 'let go';

/// Asks the tab that has the files to let go of them, and waits until it
/// has, or a few seconds, when it may not answer (an older build, say).
Future<void> takeOver() async {
  final released = Completer<void>();
  _tabs.onmessage = ((web.MessageEvent event) {
    if (event.data.dartify() == _letGo && !released.isCompleted) released.complete();
  }).toJS;
  _tabs.postMessage(_takeOver.toJS);
  await released.future.timeout(const Duration(seconds: 5), onTimeout: () {});
  _tabs.onmessage = null;
}

final class _OpfsFile implements VirtualFileSystemFileV1 {
  _OpfsFile(this._fs, this._memory, this._path);

  final OpfsFileSystem _fs;
  final VirtualFileSystemFile _memory;
  final String _path;

  bool get _kept => !_fs._memoryOnly.contains(_path);

  @override
  void xRead(Uint8List target, int fileOffset) => _memory.xRead(target, fileOffset);

  @override
  void xWrite(Uint8List buffer, int fileOffset) {
    _memory.xWrite(buffer, fileOffset);
    if (_kept) _fs._write(_path, buffer, fileOffset);
  }

  @override
  void xTruncate(int size) {
    _memory.xTruncate(size);
    if (_kept) _fs._send(_Message(op: 'truncate', path: _path, size: size));
  }

  @override
  void xSync(int flags) {
    if (_kept) _fs._send(_Message(op: 'sync', path: _path));
  }

  @override
  int xFileSize() => _memory.xFileSize();

  @override
  void xLock(int mode) => _memory.xLock(mode);

  @override
  void xUnlock(int mode) => _memory.xUnlock(mode);

  @override
  int xCheckReservedLock() => _memory.xCheckReservedLock();

  @override
  void xClose() {
    _memory.xClose();
    // One SQLite deletes once it's done with it is gone now.
    if (_fs._memory.xAccess(_path, 0) == 0) _fs._memoryOnly.remove(_path);
  }

  @override
  int get xDeviceCharacteristics => 0;

  @override
  int get xSectorSize => 4096;

  @override
  int xFileControl(SqliteFileControl op, int ptr) => SqlError.SQLITE_NOTFOUND;
}
