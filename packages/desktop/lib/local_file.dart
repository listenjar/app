// The address a player plays a file on this device from: the file's own.
// In a browser, where a download is one of the browser's files, an address
// the browser makes for it (local_file_web.dart).
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';

/// Plays [file], until [token] is cancelled.
Future<Uri> playable(File file, CancellationToken token) async => file.uri;
