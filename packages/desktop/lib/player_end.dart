// Ends each libmpv with the Dart that plays it.
//
// libmpv tells Dart of its events from threads of its own, through a callback
// of this isolate's (media_kit's, in release builds), and plays on when the
// isolate is gone: iOS takes a scene from an app that plays in the background,
// and macOS closes the app, and Flutter's engine goes with either. The next
// event then called a callback that wasn't there, which ends the process. A
// native finalizer runs before the isolate's callbacks are deleted, so it's
// what takes the callback from libmpv, and stops it (native/player_end.c).
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as mpv;
import 'package:media_kit/media_kit.dart' as mk;
// The library its players play with, which it doesn't export.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart' show NativeLibrary;

/// native/player_end.c's PlayerEnd.
final class _End extends Struct {
  external Pointer<mpv.mpv_handle> player;
  external Pointer<Void> setWakeupCallback;
  external Pointer<Void> commandAsync;
}

@Native<Void Function(Pointer<_End>)>(symbol: 'listenjar_player_end')
external void _playerEnd(Pointer<_End> end);

/// Ends a player's libmpv when this isolate ends, unless it's [cancel]led.
final class PlayerEnd implements Finalizable {
  PlayerEnd._(this._end) {
    _finalizer.attach(this, _end.cast(), detach: this);
    _waiting.add(this);
  }

  /// Once [player] has started its libmpv.
  static Future<PlayerEnd> of(mk.NativePlayer player) async {
    final handle = await player.handle;
    final library = DynamicLibrary.open(NativeLibrary.path);
    return PlayerEnd._(
      calloc<_End>()
        ..ref.player = Pointer.fromAddress(handle)
        ..ref.setWakeupCallback = library.lookup('mpv_set_wakeup_callback')
        ..ref.commandAsync = library.lookup('mpv_command_async'),
    );
  }

  static final _finalizer = NativeFinalizer(Native.addressOf<NativeFunction<Void Function(Pointer<_End>)>>(_playerEnd).cast());

  /// Held, so that only the isolate's end finalizes them.
  static final _waiting = <PlayerEnd>{};

  final Pointer<_End> _end;

  /// The player is disposed: media_kit has taken its callback, and destroys its
  /// libmpv seconds later.
  void cancel() {
    if (!_waiting.remove(this)) return;
    _finalizer.detach(this);
    calloc.free(_end);
  }
}
