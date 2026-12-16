// No Sign in with Apple sheet in a browser (apple_sheet.dart): the page goes
// to Apple's instead (apple_return_web.dart).
import 'package:cancellation_token/cancellation_token.dart';

typedef AppleSheetAnswer = ({String identityToken, String authorizationCode, String? name});

final class AppleSheetFailed implements Exception {
  const AppleSheetFailed();
}

Future<AppleSheetAnswer?> appleSheet(String hashedNonce, CancellationToken token) =>
  throw UnsupportedError('Sign in with Apple’s sheet is the iPhone’s and iPad’s');

void closeAppleSheet() {}
