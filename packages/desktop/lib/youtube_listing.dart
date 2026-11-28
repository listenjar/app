// A YouTube playlist or channel being looked at: its videos, a page at a
// time, into the library as an unfollowed show's episodes (library.dart's
// listed), so they play and keep the listener's place like any other.
// Opening one lists its first page, and every other waits for the listener
// to scroll near it: nothing syncs until they follow it, and then the whole
// listing comes with the first refresh (podcasts.dart). No widgets here.
import 'dart:async';

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';

import 'backend/api.dart' show SourceKind;
import 'library.dart';
import 'links.dart';
import 'log.dart';
import 'podcasts.dart' show sourceOf, youtubeVideos;
import 'youtube.dart';

final _log = Logger('listing');

/// How long YouTube may take over a page.
const _pageTimeout = Duration(seconds: 30);

/// Pages with nothing new, one after another, that end a listing.
const _repeatedPages = 3;

final class YouTubeListing extends ChangeNotifier {
  YouTubeListing(this._library, this._youtube, this.podcast, YouTubeLink link) : _source = sourceOf(link), _numbered = link.kind == SourceKind.playlist {
    // What it listed the last time shows at once, while YouTube is asked.
    shown = _library.listedCount(podcast).clamp(0, _firstShown);
    unawaited(more());
    if (!_numbered) unawaited(_describe());
  }

  final Library _library;
  final YouTubeService _youtube;

  /// The show in the library.
  final int podcast;
  final SourceRef _source;
  final bool _numbered;
  final _life = CancellationToken();

  static const _firstShown = 100;

  /// How many of the show's episodes the listing has come to.
  int shown = 0;

  /// A page is on its way.
  bool get loading => _loading != null;
  Future<void>? _loading;

  /// Whether the listing reached its end.
  bool ended = false;

  /// Why the last page didn't come, until one does.
  Object? error;

  /// The last page read, and every video so far. Null before the first, and
  /// after one failed, as it may be of a YouTube session that has ended:
  /// the listing then reads its way back.
  ListingPage? _page;
  final _ids = <String>{};

  /// Whether a first page came.
  bool _opened = false;

  /// Loads the next page, unless one is on its way, none is left or the
  /// last one failed ([retry]).
  Future<void> more() {
    if (ended || error != null || _followed) return Future.value();
    return _loading ??= _more().whenComplete(() {
      _loading = null;
      if (!_life.isCancelled) notifyListeners();
    });
  }

  Future<void> retry() {
    error = null;
    return more();
  }

  Future<void> _more() async {
    // Not while the widget that asked is being built or laid out.
    await Future<void>.delayed(Duration.zero);
    if (_life.isCancelled) return;
    notifyListeners();
    try {
      final token = _life.merge(TimeoutCancellationToken(_pageTimeout));
      final session = await _youtube.session(token);
      var page = _page;
      if (page == null) _ids.clear();
      final from = _ids.length;
      final videos = <Video>[];
      // Opening, the first page will do; scrolling on, something new.
      final had = _opened ? shown : -1;
      var repeated = 0;
      do {
        if (page == null && shown == 0) unawaited(_glance(session, token));
        page = page == null ? await session.firstPage(_source, token) : await session.nextPage(page, token);
        final fresh = [for (final v in page.videos) if (_ids.add(v.id)) v];
        videos.addAll(fresh);
        repeated = fresh.isEmpty ? repeated + 1 : 0;
      } while (from + videos.length <= had && page.more && repeated < _repeatedPages);
      _life.throwIfCancelled();
      _page = page;
      _opened = true;
      ended = !page.more || repeated == _repeatedPages;
      if (_followed) return;
      _library.listed(podcast, youtubeVideos(videos), from: from, numbered: _numbered);
      if (from == 0 && _numbered) {
        _library.describeYouTubeFeed(podcast, title: _text(page.title), description: _text(page.description), artworkUrl: page.artworkUrl);
      }
      shown = from + videos.length;
    } on CancelledException {
      if (!_life.isCancelled) _fail('YouTube took too long to answer');
    } catch (e, stack) {
      if (_life.isCancelled) return;
      _log.warning('Listing show $podcast failed', e, stack);
      _fail(e);
    }
  }

  void _fail(Object e) {
    error = e;
    _page = null;
  }

  /// The first few videos, as soon as YouTube's mobile website gives them,
  /// while the first page is on its way.
  Future<void> _glance(YouTube session, CancellationToken token) async {
    try {
      final seen = <String>{};
      final videos = [for (final v in await session.firstVideos(_source, token)) if (seen.add(v.id)) v];
      if (_opened || error != null || videos.isEmpty || _followed || _life.isCancelled) return;
      _library.listed(podcast, youtubeVideos(videos), from: 0, numbered: _numbered);
      shown = videos.length;
      notifyListeners();
    } catch (e) {
      // The first page is what says what's wrong.
      _log.fine('Glance at show $podcast failed', e);
    }
  }

  /// A channel's own name, picture and description, which its uploads don't
  /// say.
  Future<void> _describe() async {
    try {
      final token = _life.merge(TimeoutCancellationToken(_pageTimeout));
      final channel = await (await _youtube.session(token)).resolve(_source, token);
      _life.throwIfCancelled();
      if (_followed) return;
      _library.describeYouTubeFeed(
        podcast,
        title: channel.title,
        author: channel.title,
        description: _text(channel.description),
        artworkUrl: channel.artworkUrl,
      );
    } catch (e) {
      if (!_life.isCancelled) _log.info('Couldn’t read the channel of show $podcast', e);
    }
  }

  /// Followed, or gone: the show isn't the listing's any more.
  bool get _followed => _library.podcast(podcast)?.followed ?? true;

  static String? _text(String? value) => value == null || value.isEmpty ? null : value;

  @override
  void dispose() {
    _life.cancel();
    super.dispose();
  }
}
