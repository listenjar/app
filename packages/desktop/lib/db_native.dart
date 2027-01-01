import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart';

Future<bool> prepareDatabases() async => true;

/// Something else may be writing to the file for a moment, such as a second
/// Listenjar on a computer: this waits for it.
CommonDatabase openDatabase(String path) => sqlite3.open(path)..execute('pragma busy_timeout = 5000');
