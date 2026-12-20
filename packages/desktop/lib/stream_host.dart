// Where a browser's player asks for what the app serves it
// (stream_server.dart); the installed apps listen on loopback instead, and
// never call this. web/stream_host.dart is the browser's.

/// What a request for a range is answered with.
typedef StreamAnswer = ({int status, Map<String, String> headers, Stream<List<int>>? body});

int? streamKey(Uri url) => null;

/// libmpv reads YouTube's fragmented files as they are.
const segmentsAsHls = false;

Future<(int, Uri)> serveStream(String file, Future<StreamAnswer> Function(String file, String method, String? range) answer) =>
  throw UnsupportedError('Streams are served over loopback here');

void closeStream(int key) {}
