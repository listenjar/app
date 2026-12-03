// SQLite in a browser: sqlite3.wasm, served beside the app, with its files
// kept in IndexedDB. The whole of a database is in memory while it's open,
// which is what lets queries stay synchronous on the page's thread; writes
// reach IndexedDB a moment later.
import 'package:sqlite3/wasm.dart';

import 'web/assets.dart';

WasmSqlite3? _sqlite;

Future<void> prepareDatabases() async {
  if (_sqlite != null) return;
  final sqlite = await WasmSqlite3.loadFromUrl(assetUrl('sqlite3.wasm'));
  sqlite.registerVirtualFileSystem(await IndexedDbFileSystem.open(dbName: 'listenjar'), makeDefault: true);
  _sqlite = sqlite;
}

CommonDatabase openDatabase(String path) => _sqlite!.open(path);
