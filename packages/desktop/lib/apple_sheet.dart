// Sign in with Apple's own sheet, on iPhone and iPad
// (ios/Runner/AppleSignIn.swift). Every other platform opens Apple's page in
// the browser instead (signin.dart).
import 'package:cancellation_token/cancellation_token.dart';
import 'package:objective_c/objective_c.dart' as objc;

import 'runner_ios.g.dart' as ios;

/// What the sheet answered: what the API trades for a session, and the
/// person's name, which Apple gives only the first time they sign in.
typedef AppleSheetAnswer = ({String identityToken, String authorizationCode, String? name});

/// The sheet Apple couldn't finish: it answered no token.
final class AppleSheetFailed implements Exception {
  const AppleSheetFailed();
}

/// The sheet that is open. Its answer comes as a message, which may come
/// after the sheet it's about is closed.
Object? _sheet;

/// Opens the sheet for the SHA-256 of a nonce the app keeps, [hashedNonce],
/// until it answers or [token] is cancelled. Null when the person closed it;
/// [AppleSheetFailed] when it answered no token.
Future<AppleSheetAnswer?> appleSheet(String hashedNonce, CancellationToken token) {
  closeAppleSheet();
  final sheet = _sheet = Object();
  final answer = CancellableCompleter<AppleSheetAnswer?>(token, onCancel: closeAppleSheet);
  final opened = ios.LJAppleSignIn.openWithNonce(
    objc.NSString(hashedNonce),
    onAnswer: ios.ObjCBlock_ffiVoid_NSString_NSString_NSString_bool.listener((identityToken, code, name, cancelled) {
      if (!identical(_sheet, sheet) || answer.isCompleted) return;
      _sheet = null;
      if (identityToken != null && code != null) {
        answer.complete((identityToken: identityToken.toDartString(), authorizationCode: code.toDartString(), name: name?.toDartString()));
      } else if (cancelled) {
        answer.complete(null);
      } else {
        answer.completeError(const AppleSheetFailed());
      }
    }, keepIsolateAlive: false),
  );
  if (!opened) answer.completeError(StateError('open Sign in with Apple'));
  return answer.future;
}

void closeAppleSheet() {
  if (_sheet == null) return;
  _sheet = null;
  ios.LJAppleSignIn.close();
}
