// What went wrong, told to Listenjar so it can be fixed: the errors the app
// logs (log.dart), uncaught ones among them, go to kaput.listenjar.com, the error
// tracker Listenjar runs itself (github.com/meoyawn/kaput), which files each
// under its issue.
//
// A release sends them whatever the listener said of counting its use
// (analytics.dart): nothing asks, and no switch turns them off, as they say
// nothing of anyone. Never with who they are: no session, no install ID. Nor with what they play, follow or search for: of an
// error goes its kind, where in the app it happened, the stack, and its first
// line with everything that could name a show, an episode or a place cut out
// ([scrub]): links, IDs, numbers, file paths and anything in quotes.
//
// A failure of the network on the way isn't reported (transfer.dart's
// `passing`): it says nothing of the app. Nor is what an outside server or the
// listener's plan refuses ([_external]). What YouTube refuses a browser, and
// the media it refuses any app, is one issue for each kind, wherever the app
// met it. The same error goes once a day from a running app, so that an
// issue's count is near how many listeners meet it and not how often one
// does; reports go a minute apart at most, and what waits when the app closes
// is lost. One per process; no widgets here.
import 'dart:async';
import 'dart:io' show IOException;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';
import 'package:kaput/kaput.dart';

import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart';
import 'apk_updates.dart' if (dart.library.js_interop) 'apk_updates_web.dart' show apkUpdatesContext;
import 'browser.dart' if (dart.library.js_interop) 'browser_web.dart';
import 'log.dart' show uncaughtLogger;
import 'os.dart';
import 'patches.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'analytics.dart' show AnalyticsDropped, AnalyticsRefused, ClockOff;
import 'artwork.dart' show UnreadablePicture;
import 'backend/api.dart' show ApiStatusException;
import 'faststart.dart' show NotRewritable;
import 'human_check.dart' show HumanCheckFailed, notAPerson;
import 'playback_diagnostics.dart' show PlaybackHang, capturePlaybackContext;
import 'rss.dart' show FeedStatus, NotAFeed;
import 'signin.dart' show SignInRefused;
import 'sound.dart' show SoundException;
import 'sync.dart' show PlanLimit;
import 'transfer.dart' show TransferStatusException, passing;
import 'uploads.dart' show NotAudio;
import 'youtube.dart' show CaptionsRefused, MediaUnavailable, RateLimited, SignInRequired, UnreadItem, VideoUnavailable, YouTubeRefusal;

final _log = Logger('diagnostics');

/// The commit a web build is of, which its source maps were uploaded under
/// (`moon run app:web`). A release for a device has none: [_build] names it.
const _commit = String.fromEnvironment('LISTENJAR_BUILD');

final class Diagnostics {
  /// [allowed] says whether this build reports at all: a release does.
  Diagnostics(Uri server, http.Client client, {required bool Function() allowed})
    : _kaput = Kaput(
        server,
        platform: Platform.operatingSystem,
        system: _system(),
        client: client,
        allowed: allowed,
        // Scrubbed here, each error by its kind's rule.
        scrub: (text) => text,
      );

  final Kaput _kaput;
  StreamSubscription<LogRecord>? _records;
  String? _version;

  /// When each error last went, by what tells one from another.
  final _told = <String, DateTime>{};
  static const _tellAgain = Duration(days: 1);
  static const _tellingFrames = 8;

  /// Whether [error], as it would be reported, hasn't gone from [stack] for a
  /// day. The numbers it says don't make it another.
  bool _news(String error, StackTrace? stack) {
    final now = DateTime.now();
    _told.removeWhere((_, at) => now.difference(at) >= _tellAgain);
    final key = '${error.replaceAll(_digits, '0')}\n${'$stack'.split('\n').take(_tellingFrames).join('\n')}';
    if (_told.containsKey(key)) return false;
    _told[key] = now;
    return true;
  }

  /// Reports what's logged from now on.
  void start() {
    keepDeepStacks();
    if (_records == null) {
      _records = Logger.root.onRecord.listen(_logged);
      onPageLeave(() => unawaited(_kaput.flush()));
    }
    unawaited(packageInfo().then<void>((info) => _version = info.version, onError: (_) {}));
  }

  void _logged(LogRecord r) {
    final error = r.error;
    // Its own failures would report themselves.
    if (error == null || r.level < Level.WARNING || r.loggerName == _log.name) return;
    final hang = error is PlaybackHang ? error : null;
    if (hang == null && (error is CancelledException || passing(error) || _missingYouTube(error) || _external(error))) return;
    final errorType = kindOf(error);
    // A kind alone is the whole message of most of the app's own errors.
    final message = _runtimes(error) ? scrubCode('$error') : scrub(error is NotRewritable ? '$error: ${error.reason}' : '$error');
    final where = '${r.loggerName}: ${scrub(r.message)}';
    // YouTube's doing, whichever of the app's code heard of it.
    final refusal = error is YouTubeRefusal;
    // What was logged without one, or with an empty one (an error that came
    // from another thread), still says who logged it.
    final stack = refusal ? null : switch (r.stackTrace) {
      final stack? when '$stack'.trim().isNotEmpty => stack,
      _ => _loggedFrom(StackTrace.current),
    };
    if (!_news('$errorType\n${refusal ? '' : where}\n$message', stack)) return;
    final rawContext = hang != null
      ? (hang.context ?? capturePlaybackContext(reason: hang.reason))
      : _playbackLoggers.contains(r.loggerName)
      ? capturePlaybackContext()
      : (r.loggerName == 'updates' && Platform.isAndroid ? apkUpdatesContext() : null);
    _kaput
      ..version = _version
      ..build = _build(_version)
      ..report(
        error,
        stack,
        kind: hang != null ? Kind.hang : null,
        type: errorType,
        message: message,
        place: refusal ? 'youtube: Refused' : where,
        handled: r.loggerName != uncaughtLogger,
        context: rawContext == null && !refusal ? null : scrubContext({if (refusal) 'where': where, ...?rawContext}),
      );
  }

  /// The build the tracker knows this one as, for the commit its frames link
  /// to: a web build's commit, a release's platform and version, and its
  /// patch, whose Dart is a later commit's (.github/workflows/release.yaml).
  String? _build(String? version) {
    if (_commit.isNotEmpty) return _commit;
    if (version == null) return null;
    final patch = patches.value?.running;
    return '${Platform.operatingSystem}-$version${patch == null ? '' : '-patch$patch'}';
  }
}

/// `iOS 19.2`, of "Version 19.2 (Build 23C55)"; on Android, `Android 9 (API 28)`
/// from `Build.VERSION`, since `Platform.operatingSystemVersion` is the build ID.
/// A browser says its own.
String? _system() => switch (Platform.operatingSystem) {
  'web' => null,
  'android' => androidSystem() ?? 'Android',
  final os => '${const {'ios': 'iOS', 'macos': 'macOS', 'android': 'Android', 'windows': 'Windows', 'linux': 'Linux'}[os] ?? os} ${RegExp(r'\d+(\.\d+)*').firstMatch(Platform.operatingSystemVersion)?.group(0) ?? ''}'.trim(),
};

/// [here] without its first frames, which are the logging's own and this
/// file's: what is left starts at whoever logged the error.
StackTrace _loggedFrom(StackTrace here) {
  final lines = here.toString().trimRight().split('\n');
  final from = lines.take(_loggingFrames).toList().lastIndexWhere(_logging.hasMatch);
  if (from >= 0) return StackTrace.fromString(lines.skip(from + 1).join('\n'));
  // Minified dart2js stacks don't match [_logging]; drop StackTrace.current
  // and Diagnostics._logged so kaput walks past dart:async / package:logging
  // library frames to the real caller after resolving the source map.
  final start = lines.isNotEmpty && !lines.first.contains('@') && !lines.first.trimLeft().startsWith('at ') ? 1 : 0;
  return StackTrace.fromString(lines.skip(start + 2).join('\n'));
}

const _playbackLoggers = {'player', 'watch', 'sound', 'picture', 'stream'};

/// More than the logging's own frames ever are.
const _loggingFrames = 16;
final _logging = RegExp(r'package:logging/|\bLogger\.(log|warning|severe|shout)\b|diagnostics\.dart|Diagnostics\._logged');

/// External refusals and expected user/publisher boundaries that say nothing
/// of a bug in the app. On web, YouTube bot-checks and rate limits still
/// report so we see when Listenjar's own tunnel/WARP address is flagged.
bool _external(Object error) => switch (error) {
  SignInRequired(:final botCheck) => !kIsWeb || !botCheck,
  RateLimited() || CaptionsRefused() => !kIsWeb,
  // A newer load took its place.
  SoundException(message: 'interrupted') => true,
  VideoUnavailable() || PlanLimit() || SignInRefused() || FeedStatus() || NotAFeed() => true,
  // Nobody was there to press Cloudflare's box, or it wouldn't have them.
  _ => notAPerson(error),
};

/// YouTube saying a channel or playlist doesn't exist: gone from YouTube, not
/// a fault of the app.
bool _missingYouTube(Object error) {
  if (error is! InnertubeError) return false;
  final message = error.message.toLowerCase();
  return message.contains('channel does not exist') || message.contains('playlist does not exist');
}

/// The errors the language's runtime words itself, of the app's code and never
/// of what a listener has: what they quote is a type's or a member's name.
bool _runtimes(Object error) => error is NoSuchMethodError || error is TypeError || error is UnimplementedError;

/// [text]'s first line, as [scrub] leaves it but with what it quotes.
String scrubCode(String text) => text.split('\n').first.replaceAll(_link, '‹link›').replaceAll(_path, '‹path›').trim();

/// What kind of error [error] is: its type's name. A browser's build has no
/// names for its types (`minified:Class3904`), so there the app's own errors
/// and Dart's usual ones say theirs here, and any other the nearest of them
/// with what the build calls it, which still tells one kind from another
/// within a build.
String kindOf(Object error) {
  if (error is PlaybackHang) return error.type;
  final named = '${error.runtimeType}';
  if (!named.startsWith('minified:')) return named;
  final known = switch (error) {
    RateLimited() => 'RateLimited',
    SignInRequired() => 'SignInRequired',
    MediaUnavailable() => 'MediaUnavailable',
    CaptionsRefused() => 'CaptionsRefused',
    VideoUnavailable() => 'VideoUnavailable',
    UnreadItem() => 'UnreadItem',
    HumanCheckFailed() => 'HumanCheckFailed',
    InnertubeError() => 'InnertubeError',
    SoundException() => 'SoundException',
    TransferStatusException() => 'TransferStatusException',
    NotAFeed() => 'NotAFeed',
    FeedStatus() => 'FeedStatus',
    PlanLimit() => 'PlanLimit',
    SignInRefused() => 'SignInRefused',
    NotAudio() => 'NotAudio',
    NotRewritable() => 'NotRewritable',
    UnreadablePicture() => 'UnreadablePicture',
    AnalyticsRefused() => 'AnalyticsRefused',
    AnalyticsDropped() => 'AnalyticsDropped',
    ClockOff() => 'ClockOff',
    ApiStatusException() => 'ApiStatusException',
    http.ClientException() => 'ClientException',
    FormatException() => 'FormatException',
    TimeoutException() => 'TimeoutException',
    IOException() => 'IOException',
    RangeError() => 'RangeError',
    ArgumentError() => 'ArgumentError',
    StateError() => 'StateError',
    UnsupportedError() => 'UnsupportedError',
    TypeError() => 'TypeError',
    AssertionError() => 'AssertionError',
    NoSuchMethodError() => 'NoSuchMethodError',
    ConcurrentModificationError() => 'ConcurrentModificationError',
    _ => null,
  };
  return known ?? '${error is Error ? 'Error' : 'Exception'} ($named)';
}

/// [text]'s first line, without what could say what a listener plays, follows
/// or searches for, or who they are:
///
/// - links, but for the host of the services every listener's app talks to;
/// - anything in quotes, as the app quotes a show's title;
/// - file paths, which name the person on a computer;
/// - IDs and long numbers: a video's, a channel's, a show's in Apple's
///   directory. Whatever is 8 characters or more of letters, digits, `-` and
///   `_` and isn't a word, a `CamelCase` name or a `CONSTANT`.
///
/// What a format error quotes of what it read is on its later lines, and goes
/// with them.
String scrub(String text) => text
  .split('\n')
  .first
  .replaceAllMapped(_link, (m) => _known.hasMatch(m[1]!) ? 'https://${m[1]}/…' : '‹link›')
  .replaceAll(_quoted, '‹…›')
  .replaceAll(_path, '‹path›')
  .replaceAllMapped(_token, (m) => _word.hasMatch(m[0]!) ? m[0]! : '‹id›')
  .trim();

/// Recursively scrubs every string inside a diagnostic context map so links,
/// paths, quoted titles, and IDs can never reach kaput.
Map<String, Object?> scrubContext(Map<String, Object?> context) => {
  for (final entry in context.entries) entry.key: _scrubContextValue(entry.value),
};

Object? _scrubContextValue(Object? value) => switch (value) {
  String() => scrub(value),
  Map<String, Object?>() => scrubContext(value),
  Map() => {for (final entry in value.entries) '${entry.key}': _scrubContextValue(entry.value)},
  List() => [for (final item in value) _scrubContextValue(item)],
  _ => value,
};

final _digits = RegExp(r'\d+(?:\.\d+)?');
final _link = RegExp(r'''\b[a-z][a-z0-9+.-]*://(?:[^\s/@]*@)?([^\s/:?#"'<>]*)[^\s"'<>)]*''', caseSensitive: false);
final _known = RegExp(r'(^|\.)(youtube\.com|youtu\.be|googlevideo\.com|googleapis\.com|listenjar\.com|apple\.com|shorebird\.dev)$');
final _quoted = RegExp(r'''“[^”]*”|"[^"]*"|(?<![A-Za-z0-9’'])'[^']*'|‘[^’]*’(?![a-z])''');
final _path = RegExp(r'''(?:\b[A-Za-z]:\\|(?<![\w.:/‹›…])[~.]{0,2}/)[^\s:,;)"']*[/\\][^\s:,;)"']*''');
final _token = RegExp(r'(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])|\d{5,}');
final _word = RegExp(r'^(?:[A-Z]?[a-z]{2,}(?:[A-Z][a-z]{2,})*|[A-Z]+(?:_[A-Z]+)*|[a-z]+(?:[-_][a-z]+)*)$');
