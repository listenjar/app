// What iOS does to an app it suspends: the sockets it listens on are taken
// away, which nothing tells it of. From then on they refuse everyone.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final _process = DynamicLibrary.process();

typedef _Name = int Function(int, Pointer<Uint8>, Pointer<Uint32>);
final _getsockname = _process.lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Pointer<Uint32>), _Name>('getsockname');
final _getpeername = _process.lookupFunction<Int32 Function(Int32, Pointer<Uint8>, Pointer<Uint32>), _Name>('getpeername');
final _open = _process.lookupFunction<
  Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Int32,)>),
  int Function(Pointer<Utf8>, int, int)
>('open');
final _dup2 = _process.lookupFunction<Int32 Function(Int32, Int32), int Function(int, int)>('dup2');
final _close = _process.lookupFunction<Int32 Function(Int32), int Function(int)>('close');

/// Takes the socket this process listens on at [port], on macOS. Its
/// descriptor stays in use, so closing it later closes nothing else.
void takeListener(int port) => using((arena) {
  const length = 128;
  final name = arena<Uint8>(length);
  final size = arena<Uint32>();
  final nothing = _open('/dev/null'.toNativeUtf8(allocator: arena), 2, 0);
  try {
    for (var fd = 0; fd < 4096; fd++) {
      size.value = length;
      if (_getsockname(fd, name, size) != 0 || (name[2] << 8 | name[3]) != port) continue;
      size.value = length;
      // One of its connections.
      if (_getpeername(fd, name, size) == 0) continue;
      _dup2(nothing, fd);
      return;
    }
    throw SocketException('nothing listens here', port: port);
  } finally {
    _close(nothing);
  }
});
