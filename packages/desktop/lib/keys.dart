// The app's keys: every shortcut there is, in one registry that hears each
// key the window gets, before Flutter's focus tree does. What has focus, or
// whether anything does, changes nothing: Flutter parks focus outside every
// page while it believes another app is in front, and may go on believing so
// once the window is back, which left keys handled in the tree unheard.
//
// Widgets say what their keys do with [Keys]; nothing else in the app handles
// keys (no Shortcuts, CallbackShortcuts or Focus.onKeyEvent).
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// What pressing [on] does. While the listener types, only if [typing].
typedef KeyBinding = ({SingleActivator on, void Function() run, bool typing});

/// Keys that work while [child] is there: those of the app above its
/// navigator always, those of a page while its route is the one in front,
/// and with [focus], those of a widget while it has it.
final class Keys extends StatefulWidget {
  const Keys({super.key, required this.bindings, this.focus, required this.child});
  final List<KeyBinding> bindings;
  final FocusNode? focus;
  final Widget child;

  @override
  State<Keys> createState() => _KeysState();
}

final class _KeysState extends State<Keys> {
  /// The route this is on, if any: the app's own keys are above the navigator.
  ModalRoute<Object?>? _route;

  @override
  void initState() {
    super.initState();
    if (_registry.isEmpty) {
      HardwareKeyboard.instance.addHandler(_press);
      FocusManager.instance.addEarlyKeyEventHandler(_keep);
    }
    _registry.add(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  @override
  void dispose() {
    _registry.remove(this);
    if (_registry.isEmpty) {
      HardwareKeyboard.instance.removeHandler(_press);
      FocusManager.instance.removeEarlyKeyEventHandler(_keep);
    }
    super.dispose();
  }

  bool get _on => widget.focus?.hasFocus ?? _route?.isCurrent ?? true;

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Every [Keys] there is; of those with the same key, the last, which is the
/// innermost, has it.
final _registry = <_KeysState>[];

/// The last event a binding took, until its key is let go.
KeyEvent? _taken;

bool _press(KeyEvent event) {
  if (event.synthesized) return false;
  if (event is KeyUpEvent) {
    if (event.physicalKey == _taken?.physicalKey) _taken = null;
    return false;
  }
  final keyboard = HardwareKeyboard.instance;
  final typing = listenerTypes;
  for (final keys in _registry.reversed) {
    if (!keys._on) continue;
    for (final binding in keys.widget.bindings) {
      if (!binding.on.accepts(event, keyboard) || typing && !binding.typing) continue;
      if (keys.widget.focus == null && _widgetTakes(binding.on)) return false;
      _taken = event;
      binding.run();
      return true;
    }
  }
  // Held, a key that doesn't repeat does nothing else either.
  if (event is! KeyRepeatEvent || event.physicalKey != _taken?.physicalKey) return false;
  _taken = event;
  return true;
}

/// Keeps what a binding took from the focus tree.
KeyEventResult _keep(KeyEvent event) => identical(event, _taken) ? KeyEventResult.handled : KeyEventResult.ignored;

/// Whether what has focus has its own use for [keys]: a slider for the
/// arrows, an open menu for those and escape.
bool _widgetTakes(SingleActivator keys) {
  if (keys.alt || keys.control || keys.meta || keys.shift) return false;
  final arrow = {
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  }.contains(keys.trigger);
  if (!arrow && keys.trigger != LogicalKeyboardKey.escape) return false;
  final focus = FocusManager.instance.primaryFocus?.context;
  if (focus == null) return false;
  return arrow && focus.findAncestorWidgetOfExactType<Slider>() != null || (MenuController.maybeOf(focus)?.isOpen ?? false);
}

/// Whether the listener is in a text field.
bool get listenerTypes {
  final focus = FocusManager.instance.primaryFocus?.context;
  return focus != null && (focus.widget is EditableText || focus.findAncestorWidgetOfExactType<EditableText>() != null);
}
