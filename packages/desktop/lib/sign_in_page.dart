// Google's sign-in page over the app, on iOS (ios/Runner/SignInPage.swift).
import 'dart:ffi';

import 'package:objective_c/objective_c.dart' as objc;

import 'config.dart' show appScheme;
import 'sign_in_page_ios.g.dart' as ios;

NativeCallable<Void Function()>? _cancelled;

/// Opens [url] until a page there opens an [appScheme] link, as the callback
/// page (signin.dart) does, or [closeSignInPage]. [onCancelled] hears of the
/// listener closing it. False when it couldn't open.
bool openSignInPage(Uri url, {required void Function() onCancelled}) {
  closeSignInPage();
  final cancelled = _cancelled = NativeCallable<Void Function()>.listener(onCancelled);
  return ios.LJSignInPage.open(
    objc.NSString('$url'),
    scheme: objc.NSString(appScheme),
    onCancelled: cancelled.nativeFunction,
  );
}

void closeSignInPage() {
  ios.LJSignInPage.close();
  // Which nothing calls once it's closed.
  _cancelled?.close();
  _cancelled = null;
}
