import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> prepareDatabases() async {}

CommonDatabase openDatabase(String path) => sqlite3.open(path);
