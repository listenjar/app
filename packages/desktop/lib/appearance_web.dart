// Gives the page and the browser's bars around it the app's mode
// (appearance.dart is the runners'). index.html draws by it before the app
// starts, from what's kept here, as the library isn't open by then.
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'library.dart' show Appearance;

/// index.html's function: the choice, for it to keep and draw by.
@JS('listenjarAppearance')
external void _dress(String appearance);

Future<void> dressWindow(Appearance appearance, {required bool isDark}) async {
  // A page from before index.html had it, kept by the service worker.
  if (!globalContext.has('listenjarAppearance')) return;
  _dress(appearance.name);
}
