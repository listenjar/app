// The address a browser's player plays a download from: a blob address of
// the browser's own file (web/big_files.dart), which it reads as it plays
// and seeks in, with nothing copied into the page.
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:web/web.dart' as web;

import 'web/big_files.dart';

/// Plays [file], until [token] is cancelled.
Future<Uri> playable(File file, CancellationToken token) async {
  final blob = await bigBlob(file.path);
  // Named for what it is: a file in the browser has no type, and Safari
  // plays none without one.
  final typed = blob.slice(0, blob.size, _type(file.path));
  final url = web.URL.createObjectURL(typed);
  CancellableCompleter<void>(token, onCancel: () => web.URL.revokeObjectURL(url)).future.ignore();
  return Uri.parse(url);
}

String _type(String path) => switch (path.substring(path.lastIndexOf('.') + 1).toLowerCase()) {
  'm4a' || 'm4b' || 'aac' => 'audio/mp4',
  'mp3' => 'audio/mpeg',
  'ogg' || 'oga' || 'opus' => 'audio/ogg',
  'wav' => 'audio/wav',
  'flac' => 'audio/flac',
  'mp4' || 'm4v' || 'mov' => 'video/mp4',
  // A YouTube download: its sound is the sound's player's, its picture the picture's.
  'webm' => path.contains('-video.') ? 'video/webm' : 'audio/webm',
  _ => '',
};
