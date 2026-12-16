// Apple's page in a browser, where the app is the page: nothing of it on the
// installed apps, which wait for Apple's answer on a loopback port
// (signin.dart), or ask the iPhone's sheet.
import 'package:cancellation_token/cancellation_token.dart';

import 'backend/api.dart';

/// What the page came back from Apple with: the identity token and code,
/// null when the person chose Cancel there; the person's name when Apple
/// gave it; the nonce kept for it; and whether it is to [link] the Apple
/// Account to whoever is signed in.
typedef AppleReturn = ({AppleSignIn? answer, bool link});

/// Nothing: an installed app never leaves for Apple.
AppleReturn? takeAppleReturn() => null;

Future<Never> leaveForApple(PublicApiClient api, {required bool link, required CancellationToken token}) =>
  throw UnsupportedError('Apple’s page opens in the browser');
