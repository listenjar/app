// A browser's files never leave it, so nothing is kept out of a backup
// (backups.dart).
import 'dart:io';

Future<Directory> unbacked(Directory directory) => directory.create(recursive: true);
