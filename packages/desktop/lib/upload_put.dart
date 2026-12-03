// Where a browser sends a file of its own to a presigned address by itself
// (upload_put_web.dart). The installed apps send theirs through HttpClient
// (uploads.dart), and never call this.
import 'dart:io';

import 'package:cancellation_token/cancellation_token.dart';

/// Sends [file] to [url]; what the bucket answered, and the start of what it
/// said.
Future<(int, String)> putFile(
  File file,
  String method,
  Uri url,
  Map<String, String> headers,
  void Function(int done, int total) progress,
  CancellationToken token,
) => throw UnsupportedError('Only a browser sends a file itself');
