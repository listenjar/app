// Google's page in a browser, where the app is the page: nothing of it on
// the installed apps, which wait for Google on a loopback port (signin.dart).
import 'package:cancellation_token/cancellation_token.dart';

import 'backend/api.dart';

/// What the page came back from Google with: its [code], null when the
/// person chose Cancel there, the PKCE [verifier] kept for it, and whether it
/// is to [link] the Google account to whoever is signed in.
typedef GoogleReturn = ({String? code, String verifier, String redirectUri, bool link});

/// Nothing: an installed app never leaves for Google.
GoogleReturn? takeGoogleReturn() => null;

Future<Never> leaveForGoogle(PublicApiClient api, {required bool link, required CancellationToken token}) =>
  throw UnsupportedError('Google’s page opens in the browser');
