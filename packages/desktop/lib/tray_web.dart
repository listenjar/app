// No tray in a browser (tray.dart).
import 'account.dart';
import 'feeds.dart';
import 'library.dart' show Library;

final class Tray {
  static Tray? start(Account account, Feeds feeds, Library library, {required void Function() opened}) => null;

  void show() {}

  void dispose() {}
}
