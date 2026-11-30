// Google's sign-in page over the app, on iOS (ios/Runner/SignInPage.swift).
import 'package:objective_c/objective_c.dart' as objc;

import 'config.dart' show appScheme;
import 'runner_ios.g.dart' as ios;

/// The page that is open. A page's word that it was cancelled comes as a
/// message, which may come after the page it's about is closed.
Object? _page;

/// Opens [url] until a page there opens an [appScheme] link, as the callback
/// page (signin.dart) does, or [closeSignInPage]. [onCancelled] hears of the
/// listener closing it. False when it couldn't open.
bool openSignInPage(Uri url, {required void Function() onCancelled}) {
  closeSignInPage();
  final page = _page = Object();
  return ios.LJSignInPage.open(
    objc.NSString('$url'),
    scheme: objc.NSString(appScheme),
    onCancelled: ios.ObjCBlock_ffiVoid.listener(() {
      if (identical(_page, page)) onCancelled();
    }, keepIsolateAlive: false),
  );
}

void closeSignInPage() {
  _page = null;
  ios.LJSignInPage.close();
}
