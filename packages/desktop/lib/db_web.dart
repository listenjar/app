// SQLite in a browser: sqlite3.wasm, served beside the app, with its files
// in the origin's file system (web/opfs.dart), one tab at a time. The whole
// of a database is in memory while it's open, which is what lets queries stay
// synchronous on the page's thread; writes reach the files a moment later.
// Where the page has no such file system (Firefox's private windows), they're
// kept in IndexedDB instead, which any number of tabs write over each other.
import 'package:logging/logging.dart';
import 'package:sqlite3/wasm.dart';

import 'web/assets.dart';
import 'web/opfs.dart';

Future<WasmSqlite3>? _loading;
WasmSqlite3? _sqlite;

/// False when another tab has the databases: ask it to let go
/// ([takeOver]), then ask again.
Future<bool> prepareDatabases() async {
  if (_sqlite != null) return true;
  final sqlite = await (_loading ??= WasmSqlite3.loadFromUrl(assetUrl('sqlite3.wasm')));
  VirtualFileSystem files;
  try {
    final opfs = await OpfsFileSystem.open();
    if (opfs == null) return false;
    files = opfs;
  } on Object catch (e) {
    Logger('opfs').warning('No OPFS, so IndexedDB: $e');
    files = await IndexedDbFileSystem.open(dbName: 'listenjar');
  }
  sqlite.registerVirtualFileSystem(files, makeDefault: true);
  _sqlite = sqlite;
  return true;
}

CommonDatabase openDatabase(String path) => _sqlite!.open(path);
