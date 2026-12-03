// Cloudflare's word that a person is here, which the web app's tunnel
// (lib/web/tunnel.dart) takes a pass for when no one is signed in. Turnstile
// turns away some browsers whatever a person does in them (one a program
// drives, say), and a session takes no such word: so wherever a failed check
// shows, the app says to sign in, with the way to it (ui.dart's `problem`,
// `tell` and `signInInstead`).
import 'package:youtubei/youtubei.dart' show InnertubeError;

/// Cloudflare couldn't say a person is here, so the tunnel has no pass: not a
/// far host that didn't answer, and said as it is.
final class HumanCheckFailed implements Exception {
  const HumanCheckFailed();

  @override
  String toString() => notConfirmed;
}

/// What the app says of a [HumanCheckFailed].
const notConfirmed = 'Cloudflare couldn’t confirm you’re a person. Try again in a minute, or sign in and it won’t ask.';

/// Whether [error] is a [HumanCheckFailed], or YouTube.js failed for one.
bool notAPerson(Object? error) => switch (error) {
  HumanCheckFailed() => true,
  InnertubeError(:final cause) => notAPerson(cause),
  _ => false,
};
