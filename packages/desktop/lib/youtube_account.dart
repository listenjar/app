// The listener's own YouTube account, should they sign in to it
// (youtube_sign_in.dart): YouTube shows some videos, and at times any video,
// only to who's signed in. It's the cookies youtube.com is sent, as a browser
// has them, in the system credential store, and they go nowhere but YouTube
// and Google. What asks YouTube with them is youtube.dart. No widgets here.
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'kept.dart';
import 'log.dart';

final _log = Logger('youtube.account');

/// Whether the listener is signed in to YouTube.
sealed class YouTubeSignIn {
  const YouTubeSignIn();
}

/// Not read from the credential store yet.
final class YouTubeUnread extends YouTubeSignIn {
  const YouTubeUnread();
}

final class YouTubeSignedOut extends YouTubeSignIn {
  const YouTubeSignedOut({this.byYouTube = false});

  /// Whether they were signed in and YouTube ended it: they may think they
  /// still are.
  final bool byYouTube;
}

final class YouTubeSignedIn extends YouTubeSignIn {
  const YouTubeSignedIn({
    required this.cookie,
    required this.since,
    required this.rotated,
    this.accountIndex = 0,
    this.onBehalfOfUser,
    this.visitorData,
  });

  /// The cookies, as youtube.com is sent them.
  final String cookie;

  /// When they signed in, which tells this sign-in from another.
  final DateTime since;

  /// When Google last replaced the cookies on asking (YouTube.js's
  /// `rotateCookies`).
  final DateTime rotated;

  /// Which of the cookies' accounts, and the brand channel in use, if any.
  final int accountIndex;
  final String? onBehalfOfUser;
  final String? visitorData;

  YouTubeSignedIn copyWith({String? cookie, DateTime? rotated}) => YouTubeSignedIn(
    cookie: cookie ?? this.cookie,
    since: since,
    rotated: rotated ?? this.rotated,
    accountIndex: accountIndex,
    onBehalfOfUser: onBehalfOfUser,
    visitorData: visitorData,
  );

  // Never the cookies: this ends up in logs.
  @override
  String toString() => 'signed in to YouTube since $since';
}

final class YouTubeAccount {
  static const _key = 'youtube-account';

  final _state = ValueNotifier<YouTubeSignIn>(const YouTubeUnread());
  ValueListenable<YouTubeSignIn> get state => _state;

  Future<void> _writing = Future.value();
  Future<YouTubeSignIn>? _reading;

  /// The account, read from the credential store the first time, or [again]:
  /// Android's background job keeps cookies from an isolate of its own.
  Future<YouTubeSignIn> read({bool again = false}) {
    if (kIsWeb) return Future.value(_state.value = const YouTubeSignedOut());
    if (!again && _state.value is! YouTubeUnread) return Future.value(_state.value);
    return _reading ??= _read().whenComplete(() => _reading = null);
  }

  Future<YouTubeSignIn> _read() async {
    await _writing;
    final before = _state.value;
    YouTubeSignIn kept;
    try {
      kept = _decode(await readKept(_key));
    } catch (e, stack) {
      _log.warning('Couldn’t read the YouTube account', e, stack);
      kept = before is YouTubeUnread ? const YouTubeSignedOut() : before;
    }
    // Signed in or out while it was read.
    if (!identical(_state.value, before)) return _state.value;
    final same = switch ((before, kept)) {
      (YouTubeSignedIn(cookie: final was, since: final from), YouTubeSignedIn(:final cookie, :final since)) => was == cookie && from == since,
      (YouTubeSignedOut(byYouTube: final was), YouTubeSignedOut(:final byYouTube)) => was == byYouTube,
      _ => false,
    };
    return same ? before : _state.value = kept;
  }

  Future<void> signIn(YouTubeSignedIn account) => _write(account);

  /// The cookies YouTube replaced, unless [account] signed out meanwhile.
  Future<void> refresh(YouTubeSignedIn account) async {
    if (_state.value case YouTubeSignedIn(:final since) when since == account.since) await _write(account);
  }

  Future<void> signOut({bool byYouTube = false}) => _write(YouTubeSignedOut(byYouTube: byYouTube));

  Future<void> _write(YouTubeSignIn next) {
    _state.value = next;
    return _writing = _writing.then((_) async {
      // Another is on its way.
      if (!identical(_state.value, next)) return;
      try {
        switch (_encode(next)) {
          case final value?: await keep(_key, value);
          case null: await forgetKept(_key);
        }
      } catch (e, stack) {
        _log.warning('Couldn’t keep the YouTube account', e, stack);
      }
    });
  }

  static String? _encode(YouTubeSignIn account) => switch (account) {
    YouTubeSignedIn(:final cookie, :final since, :final rotated, :final accountIndex, :final onBehalfOfUser, :final visitorData) => jsonEncode({
      'cookie': cookie,
      'since': since.toUtc().toIso8601String(),
      'rotated': rotated.toUtc().toIso8601String(),
      'account_index': accountIndex,
      'on_behalf_of_user': ?onBehalfOfUser,
      'visitor_data': ?visitorData,
    }),
    YouTubeSignedOut(byYouTube: true) => jsonEncode({'signed_out_by_youtube': true}),
    YouTubeSignedOut() || YouTubeUnread() => null,
  };

  static YouTubeSignIn _decode(String? value) => switch (value == null ? null : jsonDecode(value)) {
    {'cookie': final String cookie, 'since': final String since, 'rotated': final String rotated} && final Map<String, Object?> m => YouTubeSignedIn(
      cookie: cookie,
      since: DateTime.parse(since),
      rotated: DateTime.parse(rotated),
      accountIndex: m['account_index'] as int? ?? 0,
      onBehalfOfUser: m['on_behalf_of_user'] as String?,
      visitorData: m['visitor_data'] as String?,
    ),
    {'signed_out_by_youtube': true} => const YouTubeSignedOut(byYouTube: true),
    _ => const YouTubeSignedOut(),
  };
}
