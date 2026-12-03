// An upload from a browser: the browser sends its own file (web/big_files.dart)
// straight to the bucket, reading it as it goes, so none of it is in the
// page's memory; through the app's HttpClient all of it would be, and it
// would go the long way, through the tunnel. The bucket has to allow this
// page's origin to PUT with the headers the API signs (CORS). XMLHttpRequest
// rather than fetch, which doesn't say how much it has sent.
import 'dart:async';
import 'dart:io';
import 'dart:js_interop';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:web/web.dart' as web;

import 'web/big_files.dart';

/// Sends [file] to [url]; what the bucket answered, and the start of what it
/// said.
Future<(int, String)> putFile(
  File file,
  String method,
  Uri url,
  Map<String, String> headers,
  void Function(int done, int total) progress,
  CancellationToken token,
) async {
  final blob = await bigBlob(file.path);
  final request = web.XMLHttpRequest()..open(method, '$url');
  headers.forEach((name, value) => request.setRequestHeader(name, value));
  final done = CancellableCompleter<(int, String)>(token, onCancel: () => request.abort());
  request.upload.onprogress = ((web.ProgressEvent e) => progress(e.loaded, blob.size)).toJS;
  request.onload = ((web.Event _) {
    final said = request.responseText;
    if (!done.isCompleted) done.complete((request.status, said.length > 4096 ? said.substring(0, 4096) : said));
  }).toJS;
  // The browser says no more than that it failed: no network, and a bucket
  // that doesn't take uploads from this page, look alike.
  request.onerror = ((web.Event _) {
    if (!done.isCompleted) done.completeError(SocketException('The browser couldn’t send the upload to ${url.host}: no network, or it takes no uploads from this page'));
  }).toJS;
  request.send(blob);
  return done.future;
}
