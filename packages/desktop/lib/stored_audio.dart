// Listenjar's stored copies of YouTube videos (findAudio, public.yaml): what
// listeners with a show in their Cloud uploaded, one copy per video for
// everyone. Every signed-in listener, on any plan, plays the copy Listenjar
// has before YouTube's stream (player.dart): it starts sooner and asks
// nothing of YouTube, and the more listeners keep shows in their Cloud, the
// more plays come from Listenjar. A show's page asks about its videos as it
// opens ([StoredAudioLookup.ask]); a video not asked about lately is asked
// about alone before it plays. A feed in the listener's Cloud that publishes
// an episode, here or anywhere, makes what wasn't stored worth asking about
// again. Signed out, nothing is asked.
import 'dart:async';
import 'dart:math' show min;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:logging/logging.dart';

import 'account.dart';
import 'backend/api.dart' show AudioQuery;
import 'feeds.dart';
import 'links.dart' show canonicalSourceUrl;

final _log = Logger('stored audio');

/// An answer is trusted this long: a video may be stored since, or let go.
const _fresh = Duration(minutes: 10);

/// The most sources one ask takes.
const _most = 500;

/// How long playing waits for an answer before going to YouTube.
const _patience = Duration(seconds: 3);

final class StoredAudioLookup {
  StoredAudioLookup(this._account, this._feeds) {
    _account.addListener(_accountChanged);
    _feeds.addListener(_feedsChanged);
  }

  final Account _account;
  final Feeds _feeds;
  String? _user;

  /// When each feed in the Cloud last published, and how many videos this
  /// device uploaded to it, as last seen.
  String? _published;

  /// Counts the times [_published] changed: a "not stored" asked before the
  /// last change is out of date when it comes.
  int _generation = 0;

  /// Where each video asked about is stored, by its canonical source URL,
  /// null where it isn't, and when that was answered.
  final _known = <String, ({Uri? url, DateTime at})>{};
  final _asking = <String, Future<void>>{};

  void _accountChanged() {
    if (_account.user?.id == _user) return;
    _user = _account.user?.id;
    _known.clear();
  }

  /// A feed in the Cloud published or lost an episode, or this device
  /// uploaded one before the list says so: a video that wasn't stored may
  /// be now.
  void _feedsChanged() {
    final published = [for (final f in _feeds.cloud) '${f.id} ${f.changedAt} ${_feeds.statusOf(f)?.added}'].join('\n');
    if (published == _published) return;
    _published = published;
    _generation++;
    _known.removeWhere((_, known) => known.url == null);
  }

  bool _isFresh(String source) => switch (_known[source]) {
    final known? => DateTime.now().difference(known.at) < _fresh,
    null => false,
  };

  /// Asks about the videos at [sourceUrls] not asked about lately, in the
  /// background.
  void ask(Iterable<String> sourceUrls) {
    if (_account.user == null) return;
    final wanted = [
      for (final source in {for (final url in sourceUrls) canonicalSourceUrl(url)})
        if (!_isFresh(source) && !_asking.containsKey(source)) source,
    ];
    for (var i = 0; i < wanted.length; i += _most) {
      final some = wanted.sublist(i, min(i + _most, wanted.length));
      unawaited(_ask(some, CancellationToken()).catchError((Object e) {
        _log.info('Couldn’t ask about ${some.length} videos', e);
      }));
    }
  }

  Future<void> _ask(List<String> sources, CancellationToken token) {
    final at = DateTime.now();
    final generation = _generation;
    final asking = _account.api
      .findAudio(body: AudioQuery(sourceUrls: sources))
      .asCancellable(token.merge(_account.timeout()))
      .then((answer) {
        final found = {for (final a in answer) canonicalSourceUrl(a.sourceUrl): Uri.parse(a.url)};
        for (final source in sources) {
          final url = found[source];
          if (url != null || generation == _generation) _known[source] = (url: url, at: at);
        }
      });
    for (final source in sources) {
      _asking[source] = asking;
    }
    return asking.whenComplete(() {
      for (final source in sources) {
        if (identical(_asking[source], asking)) _asking.remove(source);
      }
    });
  }

  /// Where Listenjar stores the video at [sourceUrl]; null when it doesn't,
  /// signed out, or when asking takes too long.
  Future<Uri?> of(String sourceUrl, CancellationToken token) async {
    if (_account.user == null) return null;
    final source = canonicalSourceUrl(sourceUrl);
    if (!_isFresh(source)) {
      try {
        await (_asking[source] ?? _ask([source], token)).timeout(_patience);
      } catch (e) {
        _log.info('Couldn’t ask about $source', e);
        return null;
      }
    }
    return _known[source]?.url;
  }
}
