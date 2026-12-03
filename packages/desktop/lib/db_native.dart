import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart';

Future<bool> prepareDatabases() async => true;

CommonDatabase openDatabase(String path) => sqlite3.open(path);
