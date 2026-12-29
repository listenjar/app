// The tray icon (the macOS menu bar, Windows' notification area, Ubuntu's top
// bar): it says how the sync is going, brings the window to the front, syncs
// now, or quits. It shows the account and the feeds (account.dart, feeds.dart),
// with or without a window.
//
// On macOS and Windows Listenjar keeps syncing after its window closes: closing
// only hides it, and quitting is the only way the sync stops. On macOS its Dock
// icon stays for as long as it runs, as a Mac app's does, unless the listener
// chose in Settings to have it go with the window (Library.staysInDock). On
// Linux closing the window quits, as not every desktop there has a tray to
// bring it back from. Opening the menu is using the app, window or not, and is
// counted so (analytics.dart).
import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show Listenable, kDebugMode;
import 'package:nativeapi/nativeapi.dart' as native show Size;
import 'package:nativeapi_flutter/nativeapi_flutter.dart';

import 'account.dart';
import 'feeds.dart';
import 'library.dart' show Library;
import 'tray_ribbon.dart';

final class Tray {
  Tray._(this._account, this._feeds, this._library, this._icon, this._menu, this._status, this._syncNow);

  final Account _account;
  final Feeds _feeds;
  final Library _library;
  late final _shownFrom = Listenable.merge([_account, _feeds]);

  /// What the menu shows now, so an unchanged sync touches no native item.
  (String, bool)? _shown;

  /// The app's window, once the system has one to give (not yet while the
  /// first frame is being built).
  Window? _window;
  Timer? _finding;
  final TrayIcon _icon;

  // Held so the native menu and its items live as long as the tray.
  final Menu _menu;
  final MenuItem _status;
  final MenuItem _syncNow;

  /// Puts the icon in the tray, on macOS, Windows and Linux, and keeps the
  /// window from closing, except on Linux; null elsewhere, or when the system
  /// has no tray for it. [opened] is called each time its menu opens.
  static Tray? start(Account account, Feeds feeds, Library library, {required void Function() opened}) {
    if (!Platform.isMacOS && !Platform.isWindows && !Platform.isLinux) return null;
    if (!TrayManager.instance.isSupported()) return null;
    final icon = TrayIcon.create();
    final menu = Menu.create();
    if (icon == null || menu == null) return null;

    MenuItem item(String label, [void Function()? onClick]) {
      final item = MenuItem.createWithLabelAndType(label, MenuItemType.normal)!;
      if (onClick == null) {
        item.isEnabled = false;
      } else {
        item.addListener((event) {
          if (event is MenuItemClickedEvent) onClick();
        });
      }
      return item;
    }

    late final Tray tray;
    final status = item('Listenjar');
    final syncNow = item('Sync now', feeds.syncNow);
    menu
      ..addListener((event) {
        if (event is MenuOpenedEvent) opened();
      })
      ..addItem(status)
      ..addSeparator()
      ..addItem(item('Open Listenjar', () => tray.show()))
      ..addItem(syncNow)
      ..addSeparator()
      ..addItem(item('Quit Listenjar', () => Application.instance.quit(0)));

    if (Platform.isMacOS) {
      // A template image: the menu bar tints it for light, dark and selected.
      icon
        ..icon = ImageAsset.fromAsset(kDebugMode ? 'assets/tray/template_debug.png' : 'assets/tray/template.png')
        ..isIconTemplate = true
        ..iconSize = const native.Size(width: 18, height: 18);
      if (kDebugMode) addTrayRibbon(icon.nativeObject, 'assets/tray/ribbon.png', 18);
    } else {
      icon.icon = ImageAsset.fromAsset(kDebugMode ? 'assets/tray/tile_debug.png' : 'assets/tray/tile.png');
    }
    icon
      ..setTooltip('Listenjar')
      ..setContextMenu(menu)
      // A menu-bar icon opens its menu on a click; a Windows or Linux one opens
      // the window, its menu on a right click (GNOME opens it on either).
      ..setContextMenuTrigger(Platform.isMacOS ? ContextMenuTrigger.clicked : ContextMenuTrigger.rightClicked)
      ..setVisible(true);

    tray = Tray._(account, feeds, library, icon, menu, status, syncNow);
    icon.addListener((event) {
      if (event is TrayIconClickedEvent && !Platform.isMacOS) tray.show();
    });
    tray._findWindow();
    tray._shownFrom.addListener(tray._update);
    tray._update();
    return tray;
  }

  /// Takes the window once it's there, and its close button but on Linux.
  void _findWindow([int attempt = 0]) {
    final window = Application.instance.getPrimaryWindow() ?? WindowManager.instance.getCurrent();
    if (window == null) {
      if (attempt < 100) _finding = Timer(const Duration(milliseconds: 100), () => _findWindow(attempt + 1));
      return;
    }
    _window = window;
    if (Platform.isLinux) return;
    window.addListener((event) {
      if (event is WindowCloseRequestedEvent) {
        event.request.cancel();
        _hide();
      }
    });
  }

  /// The menu's first line says how the sync is going; "Sync now" needs an
  /// account.
  void _update() {
    final shown = (_feeds.summary, _account.user != null);
    if (shown == _shown) return;
    _shown = shown;
    final (status, canSync) = shown;
    _status.label = status;
    _syncNow.isEnabled = canSync;
    _icon.setTooltip('Listenjar: $status');
  }

  /// Brings the window back, in front, with its Dock icon if that went.
  void show() {
    if (Platform.isMacOS) Application.instance.setDockIconVisible(true);
    _window
      ?..show()
      ..focus();
  }

  void _hide() {
    _window?.hide();
    if (Platform.isMacOS && !_library.staysInDock) Application.instance.setDockIconVisible(false);
  }

  void dispose() {
    _shownFrom.removeListener(_update);
    _finding?.cancel();
    _icon
      ..setVisible(false)
      ..dispose();
    _menu.dispose();
  }
}
