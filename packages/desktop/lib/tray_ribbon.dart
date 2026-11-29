// The DEBUG ribbon on the macOS menu bar icon of a debug build (tray.dart).
//
// The menu bar tints a template image for light, dark and selected, and a
// template has no colour: the mark stays one, cut back from where the ribbon
// goes, and the red ribbon is a view over it. nativeapi has no call for that,
// so this sends AppKit's own messages.
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

typedef _Id = Pointer<Void>;

final class _Rect extends Struct {
  @Double()
  external double x;
  @Double()
  external double y;
  @Double()
  external double width;
  @Double()
  external double height;
}

final _objc = DynamicLibrary.process();
final _getClass = _objc.lookupFunction<_Id Function(Pointer<Utf8>), _Id Function(Pointer<Utf8>)>('objc_getClass');
final _selector = _objc.lookupFunction<_Id Function(Pointer<Utf8>), _Id Function(Pointer<Utf8>)>('sel_registerName');

/// `objc_msgSend`, once per signature it's called with.
final _send = _objc.lookupFunction<_Id Function(_Id, _Id), _Id Function(_Id, _Id)>('objc_msgSend');
final _sendId = _objc.lookupFunction<_Id Function(_Id, _Id, _Id), _Id Function(_Id, _Id, _Id)>('objc_msgSend');
final _sendInt = _objc.lookupFunction<Void Function(_Id, _Id, Long), void Function(_Id, _Id, int)>('objc_msgSend');
final _sendBool = _objc.lookupFunction<Void Function(_Id, _Id, Bool), void Function(_Id, _Id, bool)>('objc_msgSend');
final _sendRect = _objc.lookupFunction<_Id Function(_Id, _Id, _Rect), _Id Function(_Id, _Id, _Rect)>('objc_msgSend');

/// x86-64 returns a struct this size through memory, by another entry point.
final _getRect = _objc.lookupFunction<_Rect Function(_Id, _Id), _Rect Function(_Id, _Id)>(
  Abi.current() == Abi.macosX64 ? 'objc_msgSend_stret' : 'objc_msgSend',
);

_Id _class(String name) => using((arena) => _getClass(name.toNativeUtf8(allocator: arena)));
_Id _sel(String name) => using((arena) => _selector(name.toNativeUtf8(allocator: arena)));

/// Lays the [asset] over the icon of [statusItem], an `NSStatusItem` whose
/// [size]-point image is set.
void addTrayRibbon(Pointer<Void> statusItem, String asset, double size) {
  final bundled = File('${File(Platform.resolvedExecutable).parent.parent.path}'
      '/Frameworks/App.framework/Resources/flutter_assets/$asset');
  final button = _send(statusItem, _sel('button'));
  if (button == nullptr || !bundled.existsSync()) return;

  using((arena) {
    final path = _objc.lookupFunction<_Id Function(_Id, _Id, Pointer<Utf8>), _Id Function(_Id, _Id, Pointer<Utf8>)>(
      'objc_msgSend',
    )(_class('NSString'), _sel('stringWithUTF8String:'), bundled.path.toNativeUtf8(allocator: arena));
    final image = _sendId(_send(_class('NSImage'), _sel('alloc')), _sel('initWithContentsOfFile:'), path);

    final bounds = _getRect(button, _sel('bounds'));
    final frame = arena<_Rect>();
    frame.ref
      ..x = (bounds.width - size) / 2
      ..y = (bounds.height - size) / 2
      ..width = size
      ..height = size;
    // A plain view: it isn't a control, so its clicks go on to the button.
    final view = _sendRect(_send(_class('NSView'), _sel('alloc')), _sel('initWithFrame:'), frame.ref);
    // Every margin gives, so it stays in the button's middle, as the icon does.
    _sendInt(view, _sel('setAutoresizingMask:'), 1 | 4 | 8 | 32);
    _sendBool(view, _sel('setWantsLayer:'), true);
    _sendId(_send(view, _sel('layer')), _sel('setContents:'), image);
    _sendId(button, _sel('addSubview:'), view);
    // The layer and the button hold them now.
    _send(image, _sel('release'));
    _send(view, _sel('release'));
  });
}
