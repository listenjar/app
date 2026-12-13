// The transcript of the episode loaded: which ones it has (its feed's,
// YouTube's captions, on a Mac Apple Podcasts'), the one the listener reads,
// fetched once and kept on the device in `transcripts/` beside the library,
// and how its times map onto what plays. A download fetches its transcript
// with it, to read offline. No widgets here.
import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Platform;
import 'dart:typed_data' show BytesBuilder;

import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:youtubei/yt.dart' as YT; // ignore: library_prefixes

import 'config.dart' show currentConfig;
import 'library.dart';
import 'log.dart';
import 'net.dart' as net;
import 'os.dart';
import 'player.dart';
import 'rss.dart' show TranscriptLink, userAgent;
import 'transcript.dart';
import 'youtube.dart';

final _log = Logger('transcripts');

enum TranscriptSource { apple, feed, youtube }

/// A transcript an episode has somewhere, fetched or not.
final class TranscriptTrack {
  const TranscriptTrack({
    required this.key,
    required this.source,
    required this.url,
    this.type,
    this.language,
    required this.label,
    this.automatic = false,
    this.signature,
    this.caption,
  });

  /// What names it on the device: its file, and the listener's choice.
  final String key;
  final TranscriptSource source;
  final String url;
  final String? type;

  /// BCP 47, as its source says.
  final String? language;

  /// What the choice of transcripts calls it: its language, and YouTube's
  /// own name for a caption track.
  final String label;

  /// Made by speech recognition rather than by a person.
  final bool automatic;

  /// Apple's: the ShazamKit signature of the sound it was made from, which
  /// maps its times onto what plays.
  final String? signature;

  /// YouTube's: the caption track itself.
  final YT.CaptionTrackData? caption;

  String get from => switch (source) {
    TranscriptSource.apple => 'Apple Podcasts',
    TranscriptSource.feed => 'The podcast',
    TranscriptSource.youtube => 'YouTube',
  };
}

/// Finds Apple Podcasts' transcript of an episode, where there is one (a
/// Mac's apple_transcripts.dart).
typedef AppleFinder = Future<TranscriptTrack?> Function(PodcastEpisode episode, int appleShowId, CancellationToken token);

/// Maps an Apple transcript onto what plays, a stretch at a time, as it finds
/// them: [onStretches] each time it knows more, returning the full map when
/// finished (or null when nothing matched).
typedef AppleAligner = Future<List<Stretch>?> Function({
  required String signature,
  required String audio,
  required Duration? duration,
  required Duration position,
  required void Function(List<Stretch> stretches) onStretches,
  required CancellationToken token,
});

final class Transcripts extends ChangeNotifier {
  Transcripts(this._library, this._player, this._youtube, {this.apple, this.align}) {
    _player.addListener(_follow);
    _follow();
    _tidy = Timer.periodic(const Duration(hours: 1), (_) => unawaited(tidy()));
    unawaited(Future<void>.delayed(const Duration(seconds: 30), tidy));
  }

  final Library _library;
  final Player _player;
  final YouTubeService _youtube;
  final _http = HttpClient()
    ..userAgent = userAgent
    ..connectionTimeout = const Duration(seconds: 15);
  final _life = CancellationToken();
  Timer? _tidy;

  /// A Mac's (apple_transcripts.dart). Given at the start, since the
  /// episode loaded is looked up at once.
  final AppleFinder? apple;
  final AppleAligner? align;

  /// What the listener chose last for each show this run: its source and
  /// language, which the show's next episode takes too.
  final _byShow = <int, (TranscriptSource, String?)>{};

  /// Recent alignments of streamed episodes this run, so switching away and
  /// back doesn't probe the host again.
  final _aligned = <String, ({List<Stretch> stretches, DateTime at})>{};
  static const _alignedLimit = 32;
  static const _alignedFor = Duration(minutes: 30);

  /// The episode it's about: the one loaded.
  PodcastEpisode? get episode => _episode;
  PodcastEpisode? _episode;
  CancellationToken? _work;

  /// The transcripts [episode] has, best first, once [looking] is done.
  List<TranscriptTrack> get tracks => _tracks;
  List<TranscriptTrack> _tracks = const [];
  bool get looking => _looking;
  bool _looking = false;

  /// The one shown, and what it says once fetched.
  TranscriptTrack? get chosen => _chosen;
  TranscriptTrack? _chosen;
  Transcript? get transcript => _transcript;
  Transcript? _transcript;
  bool get fetching => _fetching;
  bool _fetching = false;

  /// Why [chosen] couldn't be had, until another is chosen.
  Object? get error => _error;
  Object? _error;

  /// Where what plays differs from [transcript] (Apple's, around the ads put
  /// in as it streams): null where they're one.
  List<Stretch>? get stretches => _stretches;
  List<Stretch>? _stretches;
  bool get aligning => _aligning;
  bool _aligning = false;
  CancellationToken? _aligningToken;

  /// Something shows the transcript (Now Playing's, or captions over a
  /// video): until then nothing is fetched.
  int _readers = 0;

  /// Whether the episode has a transcript to show, or may once it's looked.
  bool get available => _tracks.isNotEmpty;

  /// The transcript's time for what plays at [position]: null in an ad the
  /// transcript lacks.
  int? at(Duration position) => referenceAt(_stretches, position.inMilliseconds);

  /// Where to play for the transcript's [ms].
  Duration playerTime(int ms) => Duration(milliseconds: playerAt(_stretches, ms));

  /// A reader came: fetch the chosen transcript if it isn't here yet. Each
  /// [read] is matched by one [done]. Readers come as they're built, so the
  /// fetch starts, and says so, once the build is over.
  void read() {
    _readers++;
    if (_readers == 1) scheduleMicrotask(_want);
  }

  void done() {
    if (_readers > 0) _readers--;
  }

  void _follow() {
    final now = _player.current;
    if (now?.id == _episode?.id) {
      if (now != null) _episode = now;
      return;
    }
    _work?.cancel();
    _aligningToken?.cancel();
    _episode = now;
    _tracks = const [];
    _chosen = null;
    _transcript = null;
    _stretches = null;
    _error = null;
    _fetching = false;
    _aligning = false;
    notifyListeners();
    if (now == null) return;
    final work = _work = _life.merge(CancellationToken());
    unawaited(_find(now, work));
  }

  Future<void> _find(PodcastEpisode episode, CancellationToken work) async {
    _looking = true;
    notifyListeners();
    try {
      final found = await tracksOf(episode, work);
      if (work.isCancelled) return;
      _tracks = found;
      _chosen = await _choice(episode, found);
      // What's kept shows at once, offline too.
      if (_chosen case final chosen?) {
        if (await _kept(episode.id, chosen) case final kept?) {
          if (work.isCancelled) return;
          _transcript = kept;
          if (_library.downloadFile(episode) case final downloaded?) {
            if (await _keptStretches(episode.id, chosen, downloaded) case final cached?) {
              if (work.isCancelled) return;
              _stretches = cached;
            }
          }
          if (_stretches == null) _startAligning(episode, chosen, work);
        }
      }
    } catch (e) {
      if (work.isCancelled) return;
      _log.fine('No transcripts for episode ${episode.id}', e);
    } finally {
      if (!work.isCancelled) {
        _looking = false;
        notifyListeners();
        if (_readers > 0) _want();
      }
    }
  }

  /// The listener picks [track].
  void choose(TranscriptTrack track) {
    final episode = _episode;
    if (episode == null || track.key == _chosen?.key) return;
    _aligningToken?.cancel();
    _aligning = false;
    _chosen = track;
    _transcript = null;
    _stretches = null;
    _error = null;
    _byShow[episode.podcastId] = (track.source, track.language);
    unawaited(_writeChoice(episode.id, track.key));
    notifyListeners();
    _want(force: true);
  }

  /// Fetches the chosen transcript, if it's wanted and not here.
  void _want({bool force = false}) {
    final episode = _episode;
    final chosen = _chosen;
    final work = _work;
    if (episode == null || chosen == null || work == null || _transcript != null || (_fetching && !force)) return;
    if (_readers == 0 && !force) return;
    _fetching = true;
    _error = null;
    notifyListeners();
    // Align in parallel with fetching the transcript so stretches are ready
    // with (or right after) the words.
    if (!_aligning && _stretches == null) _startAligning(episode, chosen, work);
    unawaited(() async {
      try {
        final t = await fetch(episode, chosen, work);
        if (work.isCancelled || _chosen?.key != chosen.key) return;
        _transcript = t;
      } catch (e, stack) {
        if (work.isCancelled || _chosen?.key != chosen.key) return;
        _log.warning('Transcript ${chosen.key} of episode ${episode.id} failed', e, stack);
        _aligningToken?.cancel();
        _aligning = false;
        _stretches = null;
        _error = e;
      } finally {
        if (!work.isCancelled && _chosen?.key == chosen.key) {
          _fetching = false;
          notifyListeners();
        }
      }
    }());
  }

  /// Tries the chosen one again.
  void retry() {
    _error = null;
    // Here already: where it is in what plays is found again.
    if ((_episode, _chosen, _work) case (final episode?, final track?, final work?) when _transcript != null && !_aligning) {
      _startAligning(episode, track, work, fresh: true);
      return;
    }
    _want(force: true);
  }

  /// Apple's transcript is of the sound Apple heard, which may have had
  /// other ads, or none: its signature finds where each stretch of it is in
  /// what plays.
  void _startAligning(PodcastEpisode episode, TranscriptTrack track, CancellationToken work, {bool fresh = false}) {
    final align = this.align;
    final signature = track.signature;
    if (align == null || signature == null) return;
    final downloaded = _library.downloadFile(episode);
    final audio = downloaded?.path ?? episode.audio?.url;
    if (audio == null) return;
    final key = _alignKey(episode.id, track, audio);
    if (!fresh && downloaded == null) {
      if (_rememberedStretches(key) case final cached?) {
        _stretches = cached;
        notifyListeners();
        return;
      }
    }
    if (fresh) _aligned.remove(key);
    final sig = File('${_dir(episode.id)}/${_name(track.key)}.sig');
    _aligningToken?.cancel();
    final token = _aligningToken = work.merge(CancellationToken());
    _aligning = true;
    notifyListeners();
    unawaited(() async {
      try {
        if (!fresh && downloaded != null) {
          if (await _keptStretches(episode.id, track, downloaded) case final cached?) {
            if (token.isCancelled) return;
            _stretches = cached;
            return;
          }
        }
        if (!await sig.exists()) await _save(sig, await _bytes(Uri.parse(signature), token));
        final found = await align(
          signature: sig.path,
          audio: audio,
          duration: episode.duration,
          position: _player.prepared ? _player.position : episode.position,
          token: token,
          onStretches: (stretches) {
            if (token.isCancelled) return;
            _stretches = stretches;
            notifyListeners();
          },
        );
        if (token.isCancelled || found == null || found.isEmpty) return;
        _stretches = found;
        if (downloaded != null) {
          await _saveStretches(episode.id, track, downloaded, found);
        } else {
          _rememberStretches(key, found);
        }
      } catch (e) {
        if (!token.isCancelled) _log.info('Aligning the transcript of episode ${episode.id} failed', e);
      } finally {
        if (!token.isCancelled) {
          _aligning = false;
          notifyListeners();
        }
      }
    }());
  }

  // Finding.

  /// The transcripts [episode] has, best first.
  Future<List<TranscriptTrack>> tracksOf(PodcastEpisode episode, CancellationToken token) async {
    final found = <TranscriptTrack>[
      for (final link in _library.transcriptLinks(episode.id)) _feedTrack(link),
    ];
    final show = _library.podcast(episode.podcastId);
    final apple = this.apple;
    final appleId = show?.appleId;
    if (apple != null && appleId != null && appleId > 0 && episode.youtubeId == null) {
      try {
        if (await apple(episode, appleId, token) case final track?) found.add(track);
      } catch (e) {
        if (token.isCancelled) rethrow;
        _log.fine('Apple’s transcript of episode ${episode.id}', e);
      }
    }
    String? spoken;
    if (episode.youtubeId case final id?) {
      try {
        final session = await _youtube.session(token);
        final captions = await session.captions(id, token);
        spoken = captions.spoken;
        for (final c in captions.tracks) {
          // YouTube's machine translations of another track aren't its own.
          if (c.base_url.isEmpty || (Uri.tryParse(c.base_url)?.queryParameters.containsKey('tlang') ?? false)) continue;
          found.add(TranscriptTrack(
            key: 'youtube:$id:${c.vss_id}',
            source: TranscriptSource.youtube,
            url: c.base_url,
            type: 'application/json',
            language: c.language_code,
            // YouTube's own name says which are its speech recognition's.
            label: c.name.isNotEmpty ? c.name : '${languageName(c.language_code)}${c.kind == 'asr' ? ' (auto-generated)' : ''}',
            automatic: c.kind == 'asr',
            caption: c,
          ));
        }
      } catch (e) {
        if (token.isCancelled) rethrow;
        _log.fine('YouTube’s captions of ${episode.youtubeId}', e);
      }
    }
    // The language it's spoken in: YouTube's word for its original sound,
    // else its speech recognition's (a dub's may come first), else the
    // first transcript's.
    spoken ??= found.where((t) => t.automatic).firstOrNull?.language ?? found.firstOrNull?.language;
    final said = _base(spoken);
    final device = _base(Platform.localeName);
    int rank(TranscriptTrack t) {
      final language = _base(t.language);
      final kind = switch (t.source) {
        TranscriptSource.apple => 400,
        TranscriptSource.feed => 300 + (_timed(t.type) ? 50 : 0),
        TranscriptSource.youtube => t.automatic ? 200 : 250,
      };
      // What's said, in the words it's said in, before any translation.
      return kind + (language != null && language == said ? 100 : 0) + (language == device ? 10 : 0);
    }

    final ranked = [...found]..sort((a, b) => rank(b).compareTo(rank(a)));
    return ranked;
  }

  /// `en` of `en-US`, `en_GB` or `en-orig`.
  static String? _base(String? language) => switch (language?.split(RegExp('[-_]')).first.toLowerCase()) {
    final base? when base.isNotEmpty => base,
    _ => null,
  };

  static bool _timed(String? type) => switch (type?.toLowerCase().split(';').first.trim()) {
    'text/vtt' || 'application/x-subrip' || 'application/srt' || 'text/srt' || 'application/json' || 'application/ttml+xml' => true,
    _ => false,
  };

  TranscriptTrack _feedTrack(TranscriptLink link) => TranscriptTrack(
    key: 'feed:${link.url}',
    source: TranscriptSource.feed,
    url: link.url,
    type: link.type,
    language: link.language,
    label: link.language == null ? 'Transcript' : languageName(link.language!),
  );

  /// The one to show: the listener's choice for this episode, else for its
  /// show this run, else the best.
  Future<TranscriptTrack?> _choice(PodcastEpisode episode, List<TranscriptTrack> tracks) async {
    if (tracks.isEmpty) return null;
    final kept = await _readChoice(episode.id);
    if (tracks.where((t) => t.key == kept).firstOrNull case final t?) return t;
    if (_byShow[episode.podcastId] case (final source, final language)) {
      if (tracks.where((t) => t.source == source && t.language == language).firstOrNull case final t?) return t;
    }
    return tracks.first;
  }

  // Fetching.

  /// [track] of [episode]: kept on the device, else fetched and kept.
  Future<Transcript> fetch(PodcastEpisode episode, TranscriptTrack track, CancellationToken token) async {
    if (await _kept(episode.id, track) case final kept?) return kept;
    final body = await traced(_log, 'transcript ${track.key}', () async {
      if (track.caption case final caption?) return _captions(caption, token);
      return utf8.decode(await _bytes(Uri.parse(track.url), token), allowMalformed: true);
    }, describe: (b) => '${b.length} characters');
    token.throwIfCancelled();
    final t = await _parse(body, track.type, track.language);
    if (t == null) throw const FormatException('That isn’t a transcript Listenjar can read');
    final file = File('${_dir(episode.id)}/${_name(track.key)}.json');
    final json = jsonEncode(t.toJson());
    await _save(file, utf8.encode(json));
    return t;
  }

  /// What YouTube's caption track [caption] says, as its json3. In a browser
  /// every listener asks YouTube from the one address of Listenjar's server,
  /// which its caption server turns away ([CaptionsRefused]): there, and only
  /// there, listenjar.com's copy of the track does instead ([_siteCaptions]).
  /// An installed app asks YouTube itself, and nobody else.
  Future<String> _captions(YT.CaptionTrackData caption, CancellationToken token) async {
    try {
      return await (await _youtube.session(token)).captionTrack(caption, token);
    } on CaptionsRefused {
      if (!kIsWeb) rethrow;
      final address = Uri.tryParse(caption.base_url);
      final video = address?.queryParameters['v'];
      // A translation is YouTube's alone: listenjar.com keeps what was said.
      if (video == null || address!.queryParameters.containsKey('tlang')) rethrow;
      try {
        return await traced(
          _log,
          'captions ${caption.vss_id} of $video from listenjar.com',
          () => _siteCaptions(video, caption.vss_id).asCancellable(token),
          describe: (t) => '${t.length} characters',
        );
      } on CancelledException {
        rethrow;
      } catch (e) {
        _log.fine('listenjar.com has no captions ${caption.vss_id} of $video either', e);
      }
      rethrow;
    }
  }

  /// The json3 of track [vssId] of the YouTube video [id] that listenjar.com
  /// keeps, or reads from YouTube on the edge (apps/web's GET /captions,
  /// which answers the app in a browser alone).
  static Future<String> _siteCaptions(String id, String vssId) async {
    final response = await http
      .get(currentConfig().web.replace(path: '/captions', queryParameters: {'video': id, 'track': vssId}))
      .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) throw HttpException('listenjar.com answered ${response.statusCode} for the captions of $id');
    final body = utf8.decode(response.bodyBytes, allowMalformed: true);
    if (body.isEmpty) throw FormatException('listenjar.com sent no captions for $id');
    return body;
  }

  // Off the UI's thread, from functions of their own: a closure made in a
  // method would carry the method's context, `this` and its timer with it,
  // which can't cross to another isolate.

  static Future<Transcript?> _parse(String body, String? type, String? language) =>
    offThread(() => parseTranscript(body, type: type, language: language));

  static Future<Transcript?> _decode(String json) => offThread(() => Transcript.fromJson(jsonDecode(json)));

  /// Fetches the best transcript of [episode] to keep with its download,
  /// unless it's kept already, and aligns it against the downloaded file.
  Future<void> prefetch(PodcastEpisode episode) async {
    final token = _life.merge(TimeoutCancellationToken(const Duration(minutes: 2)));
    try {
      final tracks = await tracksOf(episode, token);
      final chosen = await _choice(episode, tracks);
      if (chosen == null) return;
      await fetch(episode, chosen, token);
      if (chosen.signature case final signature?) {
        final sig = File('${_dir(episode.id)}/${_name(chosen.key)}.sig');
        if (!await sig.exists()) await _save(sig, await _bytes(Uri.parse(signature), token));
        final align = this.align;
        final downloaded = _library.downloadFile(episode);
        if (align != null && downloaded != null && await _keptStretches(episode.id, chosen, downloaded) == null) {
          final found = await align(
            signature: sig.path,
            audio: downloaded.path,
            duration: episode.duration,
            position: episode.position,
            token: token,
            onStretches: (_) {},
          );
          if (!token.isCancelled && found != null && found.isNotEmpty) {
            await _saveStretches(episode.id, chosen, downloaded, found);
            if (_episode?.id == episode.id && _chosen?.key == chosen.key && _stretches == null && !_aligning) {
              _stretches = found;
              notifyListeners();
            }
          }
        }
      }
    } catch (e) {
      _log.fine('No transcript kept for episode ${episode.id}', e);
    }
  }

  Future<List<int>> _bytes(Uri url, CancellationToken token) async {
    final response = await net.get(_http, url, const {'accept': 'text/vtt, application/x-subrip, application/json, application/ttml+xml, text/html;q=0.8, text/plain;q=0.7, */*;q=0.5'}, token);
    if (response.statusCode != HttpStatus.ok) {
      unawaited(response.listen((_) {}).cancel());
      throw HttpException('The transcript’s server answered HTTP ${response.statusCode}', uri: url);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in net.audible(_http, response)) {
      token.throwIfCancelled();
      bytes.add(chunk);
      if (bytes.length > 32 << 20) throw const FormatException('The transcript is too big');
    }
    return bytes.takeBytes();
  }

  // Kept on the device: `transcripts/<episode>/<track>.json`, its signature
  // and alignment (for a downloaded file) beside it, and `choice`, the key of
  // the one the listener chose.

  static const _alignVersion = 1;
  static var _parts = 0;

  String _alignKey(int episode, TranscriptTrack track, String audio) => '$episode|${track.key}|$audio';

  List<Stretch>? _rememberedStretches(String key) {
    final entry = _aligned[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.at) > _alignedFor) {
      _aligned.remove(key);
      return null;
    }
    _aligned
      ..remove(key)
      ..[key] = entry;
    return entry.stretches;
  }

  void _rememberStretches(String key, List<Stretch> stretches) {
    _aligned
      ..remove(key)
      ..[key] = (stretches: stretches, at: DateTime.now());
    while (_aligned.length > _alignedLimit) {
      _aligned.remove(_aligned.keys.first);
    }
  }

  Future<List<Stretch>?> _keptStretches(int episode, TranscriptTrack track, File audio) async {
    final file = File('${_dir(episode)}/${_name(track.key)}.align');
    try {
      if (!await file.exists()) return null;
      final stat = await audio.stat();
      if (stat.type == FileSystemEntityType.notFound) return null;
      if (jsonDecode(await file.readAsString()) case {
        'v': _alignVersion,
        'size': final int size,
        'mtime': final int mtime,
        'stretches': final List raw,
      } when size == stat.size && mtime == stat.modified.millisecondsSinceEpoch) {
        return [
          for (final s in raw.cast<List>())
            (player: s[0] as int, reference: s[1] as int, length: s[2] as int),
        ];
      }
    } catch (e) {
      _log.fine('Kept alignment ${file.path} unreadable', e);
    }
    return null;
  }

  Future<void> _saveStretches(int episode, TranscriptTrack track, File audio, List<Stretch> stretches) async {
    try {
      final stat = await audio.stat();
      if (stat.type == FileSystemEntityType.notFound) return;
      final file = File('${_dir(episode)}/${_name(track.key)}.align');
      final json = jsonEncode({
        'v': _alignVersion,
        'size': stat.size,
        'mtime': stat.modified.millisecondsSinceEpoch,
        'stretches': [for (final s in stretches) [s.player, s.reference, s.length]],
      });
      await _save(file, utf8.encode(json));
    } catch (e) {
      _log.fine('Couldn’t keep alignment of episode $episode', e);
    }
  }

  String get _root => '${_library.directory.path}/transcripts';
  String _dir(int episode) => '$_root/$episode';

  static final _fnvOffset = BigInt.parse('cbf29ce484222325', radix: 16);
  static final _fnvPrime = BigInt.parse('100000001b3', radix: 16);
  static final _fnvMask = BigInt.parse('ffffffffffffffff', radix: 16);

  /// A file name for [key]: FNV-1a, 64 bits, in hex.
  static String _name(String key) {
    var hash = _fnvOffset;
    for (final unit in utf8.encode(key)) {
      hash ^= BigInt.from(unit);
      hash = (hash * _fnvPrime) & _fnvMask;
    }
    return hash.toRadixString(16);
  }

  Future<Transcript?> _kept(int episode, TranscriptTrack track) async {
    final file = File('${_dir(episode)}/${_name(track.key)}.json');
    try {
      if (!await file.exists()) return null;
      final text = await file.readAsString();
      return await _decode(text);
    } catch (e) {
      _log.fine('Kept transcript ${file.path} unreadable', e);
      return null;
    }
  }

  Future<void> _save(File file, List<int> bytes) async {
    await file.parent.create(recursive: true);
    final part = File('${file.path}.${++_parts}.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      await part.rename(file.path);
    } catch (_) {
      unawaited(part.delete().catchError((_) => part));
      rethrow;
    }
  }

  Future<String?> _readChoice(int episode) async {
    try {
      final file = File('${_dir(episode)}/choice');
      return await file.exists() ? (await file.readAsString()).trim() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeChoice(int episode, String key) async {
    try {
      await _save(File('${_dir(episode)}/choice'), utf8.encode(key));
    } catch (e) {
      _log.fine('Couldn’t keep the transcript chosen for episode $episode', e);
    }
  }

  /// Deletes what's kept of episodes gone from the library, and of those
  /// neither downloaded nor read for two months.
  Future<void> tidy() async {
    final root = Directory(_root);
    try {
      if (!await root.exists()) return;
      final ids = _library.episodeIds();
      final downloaded = {for (final e in _library.downloads()) e.id};
      final playing = _episode?.id;
      final old = DateTime.now().subtract(const Duration(days: 60));
      await for (final entry in root.list()) {
        if (entry is! Directory) continue;
        final id = int.tryParse(entry.uri.pathSegments.where((s) => s.isNotEmpty).last);
        if (id == null || id == playing) continue;
        final gone = !ids.contains(id);
        final stale = !downloaded.contains(id) && (await entry.stat()).modified.isBefore(old);
        if (gone || stale) {
          await entry.delete(recursive: true);
          _log.fine('Deleted the transcripts of episode $id (${gone ? 'gone' : 'unread'})');
        }
      }
    } catch (e) {
      _log.fine('Tidying transcripts failed', e);
    }
  }

  @override
  void dispose() {
    _tidy?.cancel();
    _life.cancel();
    _player.removeListener(_follow);
    _http.close(force: true);
    super.dispose();
  }
}

/// [code]'s language as the listener reads it, in English: `en-US` is
/// "English (US)". Codes it doesn't know stay codes.
String languageName(String code) {
  final parts = code.split(RegExp('[-_]'));
  final name = _languages[parts.first.toLowerCase()] ?? code;
  if (parts.length < 2 || !_languages.containsKey(parts.first.toLowerCase())) return name;
  final region = parts[1];
  return switch (region.toUpperCase()) {
    'US' || 'GB' || 'AU' || 'CA' || 'BR' || 'PT' || 'MX' || 'ES' || 'FR' || 'DE' || 'CH' || 'AT' || 'BE' || 'IN' || 'IE' || 'NZ' => '$name (${region.toUpperCase()})',
    '419' => '$name (Latin America)',
    'HANS' => '$name (Simplified)',
    'HANT' => '$name (Traditional)',
    _ => name,
  };
}

const _languages = {
  'ar': 'Arabic', 'bg': 'Bulgarian', 'bn': 'Bengali', 'ca': 'Catalan', 'cs': 'Czech', 'da': 'Danish', 'de': 'German',
  'el': 'Greek', 'en': 'English', 'es': 'Spanish', 'et': 'Estonian', 'fa': 'Persian', 'fi': 'Finnish', 'fil': 'Filipino',
  'fr': 'French', 'ga': 'Irish', 'he': 'Hebrew', 'iw': 'Hebrew', 'hi': 'Hindi', 'hr': 'Croatian', 'hu': 'Hungarian',
  'id': 'Indonesian', 'is': 'Icelandic', 'it': 'Italian', 'ja': 'Japanese', 'ka': 'Georgian', 'kk': 'Kazakh', 'ko': 'Korean',
  'lt': 'Lithuanian', 'lv': 'Latvian', 'ms': 'Malay', 'nb': 'Norwegian', 'no': 'Norwegian', 'nl': 'Dutch', 'pl': 'Polish',
  'pt': 'Portuguese', 'ro': 'Romanian', 'ru': 'Russian', 'sk': 'Slovak', 'sl': 'Slovenian', 'sr': 'Serbian', 'sv': 'Swedish',
  'sw': 'Swahili', 'ta': 'Tamil', 'te': 'Telugu', 'th': 'Thai', 'tr': 'Turkish', 'uk': 'Ukrainian', 'ur': 'Urdu',
  'uz': 'Uzbek', 'vi': 'Vietnamese', 'zh': 'Chinese', 'af': 'Afrikaans', 'az': 'Azerbaijani', 'be': 'Belarusian',
  'eu': 'Basque', 'gl': 'Galician', 'hy': 'Armenian', 'mk': 'Macedonian', 'mn': 'Mongolian', 'sq': 'Albanian', 'cy': 'Welsh',
};
