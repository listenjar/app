// SQLite, wherever the app runs: package:sqlite3 over FFI in the installed
// apps (db_native.dart), its WebAssembly build over the origin's file system
// in a browser (db_web.dart). Queries are synchronous on both.
import 'package:sqlite3/common.dart';

import 'db_native.dart' if (dart.library.js_interop) 'db_web.dart' as impl;

export 'package:sqlite3/common.dart' show AllowedArgumentCount, ResultSet, Row, SqliteException;

typedef Database = CommonDatabase;

/// Gets SQLite ready to open databases: call before the first
/// [openDatabase]. Nothing to do where it's linked in. False in a browser
/// whose other tab has the app's databases (db_web.dart).
Future<bool> prepareDatabases() => impl.prepareDatabases();

/// The most a database's write-ahead log keeps on disk once checkpointed: it
/// goes into the system's backups with the database (backups.dart).
const walBytes = 1 << 20;

/// Opens the database at [path], creating it if it isn't there.
Database openDatabase(String path) => impl.openDatabase(path);
