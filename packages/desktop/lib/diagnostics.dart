// What went wrong, told to Listenjar so it can be fixed: the errors the app
// logs (log.dart), uncaught ones among them, go to the API's `reportErrors`
// (diagnostics.yaml), which keeps them a short time with the server's own traces.
//
// Only while the listener lets the app's use be counted (analytics.dart), by
// the same switch and the same question, and never with who they are: no
// session, no install ID. Nor with what they play, follow or search for: of an
// error goes its kind, where in the app it happened, the stack, and its first
// line with everything that could name a show, an episode or a place cut out
// ([scrub]): links, IDs, numbers, file paths and anything in quotes.
//
// A failure of the network on the way isn't reported (transfer.dart's
// `passing`): it says nothing of the app. The same error many times is one
// report with a count, and reports go a minute apart at most; what waits when
// the app closes is lost. One per process; no widgets here.
import 'dart:async';
import 'dart:io' show IOException;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:logging/logging.dart';

import 'diagnostics/api.dart';
import 'browser.dart' if (dart.library.js_interop) 'browser_web.dart';
import 'os.dart';
import 'package:youtubei/youtubei.dart' show InnertubeError;

import 'artwork.dart' show UnreadablePicture;
import 'faststart.dart' show NotRewritable;
import 'human_check.dart' show HumanCheckFailed;
import 'rss.dart' show FeedStatus, NotAFeed;
import 'signin.dart' show SignInRefused;
import 'sound.dart' show SoundException;
import 'sync.dart' show PlanLimit;
import 'transfer.dart' show TransferStatusException, passing;
import 'uploads.dart' show NotAudio;
import 'youtube.dart' show CaptionsRefused, MediaUnavailable, RateLimited, SignInRequired;

final _log = Logger('diagnostics');

/// Errors wait this long for others to go with them.
const _gather = Duration(seconds: 5);

/// Reports go no closer together than this.
const _apart = Duration(minutes: 1);
const _callTimeout = Duration(seconds: 30);

/// As diagnostics.yaml's `ErrorReport` and `AppError` take them.
const _mostAtOnce = 20;
const _mostWaiting = 60;
const _typeLength = 100;
const _messageLength = 500;
const _whereLength = 200;
const _stackLength = 4000;
const _stackLines = 16;

final class Diagnostics {
  /// [allowed] says whether the listener lets the app's use be counted, now.
  Diagnostics(Uri api, http.Client client, {required this.allowed}) : _api = PublicApiClient(baseUri: api, send: client.send);

  final bool Function() allowed;
  final PublicApiClient _api;
  final _life = CancellationToken();

  /// What waits to be sent, by what tells one error from another, oldest
  /// first, and how many times each happened.
  final _waiting = <String, (AppError, int)>{};
  StreamSubscription<LogRecord>? _records;
  Timer? _timer;
  DateTime? _sent;
  String? _version;

  /// Reports what's logged from now on.
  void start() {
    _records ??= Logger.root.onRecord.listen(_logged);
    unawaited(packageInfo().then<void>((info) => _version = info.version, onError: (_) {}));
  }

  void _logged(LogRecord r) {
    final error = r.error;
    // Its own failures would report themselves.
    if (error == null || r.level < Level.WARNING || r.loggerName == _log.name) return;
    if (error is CancelledException || passing(error) || !allowed()) return;
    final said = scrub('$error');
    final report = AppError(
      type: _cut(kindOf(error), _typeLength),
      // A kind alone is the whole message of most of the app's own errors.
      message: said.isEmpty || said == kindOf(error) ? null : _cut(said, _messageLength),
      where: _cut('${r.loggerName}: ${scrub(r.message)}', _whereLength),
      stack: switch (r.stackTrace) {
        null => null,
        final stack => _cut(frames(stack), _stackLength),
      },
    );
    final key = '${report.type}\n${report.where}\n${report.message}';
    final before = _waiting[key];
    if (before == null && _waiting.length >= _mostWaiting) return;
    _waiting[key] = (before?.$1 ?? report, (before?.$2 ?? 0) + 1);
    _schedule();
  }

  void _schedule() {
    if (_timer != null || _waiting.isEmpty) return;
    final next = switch (_sent) {
      null => _gather,
      final sent => _apart - DateTime.now().difference(sent),
    };
    _timer = Timer(next < _gather ? _gather : next, () {
      _timer = null;
      unawaited(_send());
    });
  }

  Future<void> _send() async {
    // Turned off meanwhile: nothing of it goes.
    if (!allowed()) return _waiting.clear();
    final keys = _waiting.keys.take(_mostAtOnce).toList();
    final errors = [
      for (final key in keys)
        if (_waiting.remove(key) case (final error, final count)?)
          AppError(type: error.type, message: error.message, where: error.where, stack: error.stack, count: count > 1 ? count : null),
    ];
    _sent = DateTime.now();
    try {
      await _api
        .reportErrors(body: ErrorReport(version: _version, platform: _platform, errors: errors))
        .asCancellable(_life.merge(TimeoutCancellationToken(_callTimeout)));
    } catch (e) {
      // Lost: a report that can't go isn't worth keeping.
      _log.fine('Couldn’t report ${errors.length} errors', e);
    }
    _schedule();
  }
}

final _platform = kIsWeb ? ErrorReportPlatform.web : ErrorReportPlatform.fromJson(Platform.operatingSystem);

String _cut(String text, int length) => text.length <= length ? text : '${text.substring(0, length - 1)}…';

/// What kind of error [error] is: its type's name. A browser's build has no
/// names for its types (`minified:Class3904`), so there the app's own errors
/// and Dart's usual ones say theirs here, and any other the nearest of them
/// with what the build calls it, which still tells one kind from another
/// within a build.
String kindOf(Object error) {
  final named = '${error.runtimeType}';
  if (!named.startsWith('minified:')) return named;
  final known = switch (error) {
    RateLimited() => 'RateLimited',
    SignInRequired() => 'SignInRequired',
    MediaUnavailable() => 'MediaUnavailable',
    CaptionsRefused() => 'CaptionsRefused',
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

/// The first [_stackLines] frames of [stack]: where in the app's code, with
/// no link's query (log.dart's rule too).
String frames(StackTrace stack) =>
  stack.toString().trimRight().split('\n').take(_stackLines).map((line) => line.replaceAllMapped(_query, (m) => '${m[1]}?…')).join('\n');

final _query = RegExp(r'''(\bhttps?://[^\s?"'<>]+)\?[^\s"'<>]*''');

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

final _link = RegExp(r'''\b[a-z][a-z0-9+.-]*://(?:[^\s/@]*@)?([^\s/:?#"'<>]*)[^\s"'<>)]*''', caseSensitive: false);
final _known = RegExp(r'(^|\.)(youtube\.com|youtu\.be|googlevideo\.com|googleapis\.com|listenjar\.com|apple\.com|shorebird\.dev)$');
final _quoted = RegExp(r'''“[^”]*”|"[^"]*"|(?<![A-Za-z0-9’'])'[^']*'|‘[^’]*’(?![a-z])''');
final _path = RegExp(r'''(?:\b[A-Za-z]:\\|(?<![\w.:/‹›…])[~.]{0,2}/)[^\s:,;)"']*[/\\][^\s:,;)"']*''');
final _token = RegExp(r'(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{8,}(?![A-Za-z0-9_-])|\d{5,}');
final _word = RegExp(r'^(?:[A-Z]?[a-z]{2,}(?:[A-Z][a-z]{2,})*|[A-Z]+(?:_[A-Z]+)*|[a-z]+(?:[-_][a-z]+)*)$');
