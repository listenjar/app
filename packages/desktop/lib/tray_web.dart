// No tray in a browser (tray.dart).
import 'account.dart';
import 'feeds.dart';

final class Tray {
  static Tray? start(Account account, Feeds feeds) => null;

  void show() {}

  void dispose() {}
}
