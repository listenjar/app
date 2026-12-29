// YouTube's address for a video's sound works only from the address on the
// internet that asked for it. iOS downloads it for the app
// (system_transfers.dart), over IPv6 where the network has that, as most mobile
// ones do; Dart, which asks for it, goes over IPv4 whenever it can. So on iOS
// the app goes to YouTube as iOS does: IPv6 first, and either once that takes
// its time, or isn't there (RFC 8305, "Happy Eyeballs").
import 'dart:async';
import 'dart:io';

/// How long IPv6 has to itself.
const _headStart = Duration(milliseconds: 500);

final _youtube = RegExp(r'(^|\.)(youtube|googlevideo|googleapis)\.com$');

final class IPv6First extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) => super.createHttpClient(context)
    ..connectionFactory = (url, proxyHost, proxyPort) async {
      if (proxyHost != null) return Socket.startConnect(proxyHost, proxyPort!);
      final secure = url.isScheme('https');
      if (_youtube.hasMatch(url.host)) return _connect(url, secure: secure, context: context);
      return secure ? SecureSocket.startConnect(url.host, url.port, context: context) : Socket.startConnect(url.host, url.port);
    };
}

ConnectionTask<Socket> _connect(Uri url, {required bool secure, SecurityContext? context}) {
  final connected = Completer<Socket>();
  final attempts = <ConnectionTask<Socket>>[];

  /// Connects to [host], an address or all of a name's; the first of two counts.
  Future<void> to(Object host) async {
    final attempt = await Socket.startConnect(host, url.port);
    if (connected.isCompleted) return attempt.cancel();
    attempts.add(attempt);
    final socket = await attempt.socket;
    connected.isCompleted ? socket.destroy() : connected.complete(socket);
  }

  Future<void> overIPv6() async => to((await InternetAddress.lookup(url.host, type: InternetAddressType.IPv6)).first);

  Future<Socket> connect() async {
    final first = overIPv6();
    await Future.any([connected.future, first, Future<void>.delayed(_headStart)]).catchError((_) {});
    if (!connected.isCompleted) {
      try {
        await Future.any([connected.future, to(url.host)]);
      } catch (_) {
        // It may be that only IPv6 is there.
        await first.catchError((_) {});
        if (!connected.isCompleted) rethrow;
      }
    }
    final socket = await connected.future;
    for (final attempt in attempts) {
      attempt.cancel();
    }
    return secure ? SecureSocket.secure(socket, host: url.host, context: context) : socket;
  }

  return ConnectionTask.fromSocket(connect(), () {
    if (!connected.isCompleted) connected.completeError(const SocketException('Cancelled'));
    for (final attempt in attempts) {
      attempt.cancel();
    }
  });
}
