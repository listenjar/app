// The podcast player: one player of sound for the app's life (sound.dart,
// libmpv), handed to the system as its media session (audio_service: the lock screen, Control Centre,
// Android's media notification, macOS Now Playing and media keys, MPRIS on
// Linux; Windows' media overlay through windows_media.dart). It plays one
// episode at a time and Up Next after it, resumes where the listener
// stopped, remembers the speed, and keeps the sleep timer. The picture, if
// the episode has one, is watch.dart's: it follows the sound, and jumps with
// it. Headphone and keyboard next/previous skip within the episode by
// default, like most podcast players. No widgets here.
import 'dart:async';
import 'dart:io' hide Platform;

import 'package:audio_service/audio_service.dart';
import 'package:audio_session/audio_session.dart';
import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart';

import 'android_calls.dart' if (dart.library.js_interop) 'android_calls_web.dart';
import 'chapters.dart';
import 'downloads.dart';
import 'library.dart';
import 'links.dart' show youTubeVideoUrl;
import 'local_file.dart' if (dart.library.js_interop) 'local_file_web.dart';
import 'log.dart';
import 'media_chapters.dart';
import 'net.dart' show closeIdle;
import 'os.dart';
import 'picture.dart' show playsCodec;
import 'playback_diagnostics.dart';
import 'rss.dart' show Enclosure;
import 'sound.dart';
import 'stream_server.dart';
import 'transfer.dart' as transfer;
import 'video.dart';
import 'windows_media.dart' if (dart.library.js_interop) 'windows_media_web.dart';
import 'human_check.dart';
import 'youtube.dart';

final _log = Logger('player');

/// How often the position is saved while playing.
const _saveEvery = Duration(seconds: 5);

/// Closer than this to the end counts as finished when the listener leaves.
const _nearEnd = Duration(seconds: 20);

/// Before the sleep timer pauses, the volume fades for this long.
const _fade = Duration(seconds: 8);

const speeds = [0.8, 1.0, 1.1, 1.2, 1.3, 1.5, 1.7, 2.0, 2.5, 3.0];

/// When the sleep timer stops playback.
sealed class SleepTimer {
  const SleepTimer();
}

/// At a moment.
final class SleepAt extends SleepTimer {
  const SleepAt(this.at, this.length);
  final DateTime at;

  /// What the listener asked for, to show beside the countdown.
  final Duration length;
}

/// When the episode playing ends.
final class SleepAtEnd extends SleepTimer {
  const SleepAtEnd();
}

/// How the listener has just moved in the episode with no hand on a seek bar:
/// by a button, a key, headphones or the lock screen.
sealed class Jump {
  const Jump();
}

/// Back and forward, [by] in all: the seek bars say how far (jump_pill.dart).
final class Skips extends Jump {
  const Skips(this.by);
  final Duration by;
}

/// To a place of its own, as a click on a seek bar goes: where is all there
/// is to see.
final class Went extends Jump {
  const Went();
}

/// Where an episode's sound comes from, and what there is to see with it.
final class Source {
  const Source(this.id, this.sound, {this.pictures});

  /// What it plays, however many URLs play it in turn.
  final String id;
  final Uri sound;

  /// Its pictures, in step with the sound; null for none.
  final Future<List<Rendition>> Function()? pictures;
}

final class Player extends BaseAudioHandler with ChangeNotifier {
  Player._(this._library, this._youtube, this._downloads, this._sound);

  final Library _library;
  final YouTubeService _youtube;
  final Downloads _downloads;
  final Sound _sound;
  final _life = CancellationToken();

  /// Carries what plays to libmpv. Its connections wait
  /// for a seek past what libmpv has buffered, which otherwise
  /// starts with a TLS handshake; the media servers keep them longer than
  /// this.
  final _http = HttpClient()
    ..userAgent = null
    ..connectionTimeout = const Duration(seconds: 10)
    ..idleTimeout = const Duration(minutes: 1);
  late final _streams = StreamServer(_http);
  final _subscriptions = <StreamSubscription<Object?>>[];
  WindowsMedia? _windows;

  /// What plays its sound; a silent one in UI tests.
  static Sound Function() makeSound = openSound;

  /// Starts the player and hands it to the system. Restores what was
  /// playing when the app last stopped, paused where it was.
  static Future<Player> start(Library library, YouTubeService youtube, Downloads downloads) async {
    final session = await AudioSession.instance;
    await session.configure(const AudioSessionConfiguration.speech());
    final player = Player._(library, youtube, downloads, makeSound());
    final settings = library.settings;
    // The hourly sync's engine may have asked for the player's service before
    // this one; Android's App.java made it wait for this.
    if (Platform.isAndroid) androidPlayerStarts();
    try {
      await AudioService.init(
        builder: () => player,
        config: AudioServiceConfig(
          androidNotificationChannelId: 'com.listenjar.desktop.playback',
          // On Linux this names the player to the desktop (MPRIS Identity).
          androidNotificationChannelName: Platform.isLinux ? 'Listenjar' : 'Playback',
          androidStopForegroundOnPause: true,
          fastForwardInterval: settings.skipForward,
          rewindInterval: settings.skipBack,
          preloadArtwork: true,
        ),
      );
    } catch (e) {
      // The player still plays in the window without the system's controls.
      _log.warning('Media session unavailable', e);
    }
    if (Platform.isWindows) player._windows = await WindowsMedia.start(player);
    // The listener's speed and volume, before anything loads.
    await player._sound.setSpeed(settings.speed);
    await player._applyVolume();
    player._listen();
    // Headphones out, or another app's sound: not the time to play by itself.
    player._subscriptions
      ..add(session.becomingNoisyEventStream.listen((_) => player._notLater()))
      ..add(session.interruptionEventStream.where((e) => e.begin).listen((_) => player._notLater()));
    player._restore();
    if (kIsWeb) playbackPlayerSnapshot = player._diagnostics;
    return player;
  }

  Map<String, Object?> _diagnostics() {
    final soundFailure = switch (_source?.sound) {
      final url? => _streams.failure(url),
      null => null,
    };
    return {
      'playing': playing,
      'loading': _loading,
      'waiting': waiting,
      'advancing': advancing,
      'prepared': _prepared,
      'fromYouTube': _fromYouTube,
      'appMuted': muted,
      'appVolume': roundSeconds(_volume),
      'speed': roundSeconds(speed),
      'failures': _failures,
      if (_error != null) 'error': '$_error',
      if (soundFailure != null) 'soundStreamFailure': '$soundFailure',
    };
  }

  /// The episode loaded, playing or not.
  PodcastEpisode? get current => _current;
  PodcastEpisode? _current;

  /// What [_current] plays, once its load has found it.
  Source? get source => _source;
  Source? _source;

  /// Whether [_current] is in the sound's player yet; a restored episode
  /// loads on first play.
  bool _prepared = false;

  /// [_current]'s load and then its source in the audio player: one at a
  /// time. Another episode or [stop] cancels it, with its YouTube lookups
  /// and the ranges its stream is fetching, so a load the listener left
  /// never reaches the audio player and nothing plays twice.
  CancellationToken? _load;

  /// [_load]'s result, which a play or seek during the load waits for
  /// rather than loading the episode a second time.
  Future<bool>? _preparing;

  /// The stream of the YouTube episode that plays next, looked up shortly
  /// before this one ends ([_lookAhead]); [_prepare] takes it over, with its
  /// load, when that's the episode it loads.
  ({int episode, DateTime at, CancellationToken load, Future<Source> source})? _ahead;

  /// The end of the episode loaded was near enough to look ahead: once for
  /// each time it loads.
  bool _lookedAhead = false;

  /// How long before the end of an episode [_lookAhead] looks up the next.
  static const _aheadBy = Duration(seconds: 20);

  /// How long a looked-up stream is good for: far less than YouTube's links.
  static const _aheadFor = Duration(minutes: 30);

  /// Looking up or buffering the episode.
  bool get loading => _loading;
  bool _loading = false;

  /// Why the episode couldn't play, until another plays.
  Object? get error => _error;
  Object? _error;

  /// Whether [error] is a browser YouTube failure that the installed app avoids.
  bool get errorWantsApp => wantsApp(_error, youtube: _fromYouTube);

  /// [error] as the listener reads it.
  String? get problem => switch (_error) {
    null => null,
    VideoUnavailable(:final reason) => reason,
    final e when notAPerson(e) => notConfirmed,
    final e when wantsApp(e, youtube: _fromYouTube) => browserYouTubeNote(e),
    StateError(:final message) => message,
    final e when wantsYouTube(e) => youTubeSignInNote(e),
    SignInRequired() => 'YouTube wants to confirm you’re not a bot before it plays this. Try again later.',
    RateLimited() => 'YouTube is limiting this device for now. Try again in a few minutes.',
    MediaUnavailable() => 'YouTube refused to stream this video. Try again in a few minutes.',
    final e when _transient(e) => 'Couldn’t reach ${_fromYouTube ? 'YouTube' : 'the podcast’s server'}. Check your connection and try again.',
    SoundException(:final message) => 'Couldn’t play this episode: $message.',
    final e => 'Couldn’t play this episode: $e',
  };

  /// The sound of [_current] streams from YouTube, rather than from a
  /// podcast's host or this device.
  bool get _fromYouTube => switch (_current) {
    final episode? => episode.youtubeId != null && _sourceId(episode) == episode.youtubeId,
    null => false,
  };

  bool get playing => _sound.playing;
  double get speed => _sound.speed;

  /// How loud it plays, 0 to 1, as the listener set it; kept on this device
  /// ([Library.volume]).
  double get volume => _volume;
  late double _volume = _library.volume;

  /// Silenced ([setMuted]), whatever [volume]; kept on this device.
  bool get muted => _library.muted;

  /// The sleep timer's fade, under the listener's volume: 1 but in its
  /// last seconds.
  double _fadeLevel = 1;

  Future<void> _applyVolume() => _sound.setVolume(muted ? 0 : _volume * _fadeLevel);

  /// Sets the volume; kept on this device once [keep] (a slider keeps it
  /// when let go, not at every step of a drag). Turning it up unmutes.
  Future<void> setVolume(double volume, {bool keep = true}) async {
    _volume = volume.clamp(0.0, 1.0);
    if (keep) _library.volume = _volume;
    if (muted && _volume > 0) _library.muted = false;
    notifyListeners();
    await _applyVolume();
  }

  /// A click on the speaker, or M.
  Future<void> toggleMute() => setMuted(!muted);

  /// Silences it, or brings back the volume it had. Muted at nothing, it
  /// comes back at half, not silent.
  Future<void> setMuted(bool on) async {
    _library.muted = on;
    if (!on && _volume == 0) {
      _volume = 0.5;
      _library.volume = _volume;
    }
    notifyListeners();
    await _applyVolume();
  }
  Duration get position => _sound.position;
  Duration? get duration => _sound.duration ?? _current?.duration;
  Stream<Duration> get positionStream => _sound.positionStream;
  Stream<Duration> get bufferedStream => _sound.bufferedStream;

  /// The sound is on its way: loading, or waiting for the network.
  bool get waiting => loading || _sound.state == SoundState.buffering;

  /// The sound is in its player.
  bool get prepared => _prepared;

  /// The sound is moving on, not waiting nor paused.
  bool get advancing => _prepared && _sound.playing && _sound.state == SoundState.ready;

  /// Carries a picture to libmpv, as it does the sound.
  StreamServer get streams => _streams;

  /// Whether [episode] shows its picture: its show's tab in Now Playing.
  bool watches(PodcastEpisode episode) => episode.hasVideo && (_library.podcast(episode.podcastId)?.watch ?? true);

  /// What the sound waits for as it jumps somewhere: the picture on screen,
  /// told to go there too; null where there is none. Set where that's known
  /// (watch.dart).
  Future<void>? Function(Duration to) alongside = (_) => null;

  /// Whether the device is offline. Set where that's known.
  bool Function() offline = () => false;

  /// Hears each episode that plays to its end. Set where it's wanted.
  void Function() playedToEnd = () {};

  /// Where Listenjar stores the YouTube video at a source URL, if it does
  /// (stored_audio.dart): played before YouTube's stream. Set where that's
  /// known.
  Future<Uri?> Function(String sourceUrl, CancellationToken token) stored = (_, _) async => null;

  /// Whether [episode] has a picture to show now: offline, only one that's
  /// on the device.
  bool canWatch(PodcastEpisode episode) => episode.hasVideo && (episode.videoPath != null || !offline());

  /// Puts [episode]'s show on its Video tab, or Audio. An episode whose
  /// video is another file than its sound loads that, where it was.
  Future<void> setWatch(PodcastEpisode episode, bool watch) async {
    _library.setWatch(episode.podcastId, watch);
    notifyListeners();
    final current = _current;
    if (current == null || current.podcastId != episode.podcastId || _preparing == null && !_prepared) return;
    if (_source?.id == _sourceId(current)) return;
    final playing = _sound.playing;
    if (_prepared) _resumeAt = position;
    _cancelLoad();
    _prepared = false;
    await (playing ? play() : _prepare());
  }

  /// The chapters of the episode loaded, from the audio's own metadata (its
  /// download, or its stream) or, for a YouTube video, from YouTube; none
  /// until it loads. Kept in memory only, for this episode.
  List<Chapter> get chapters => _chapters;
  List<Chapter> _chapters = const [];

  /// To the start of the next chapter.
  Future<void> nextChapter() async {
    final list = chapters;
    final i = chapterAt(list, position);
    if (i + 1 < list.length) await seek(list[i + 1].start);
  }

  /// To the start of this chapter, or of the one before when this one
  /// has only just begun.
  Future<void> previousChapter() async {
    final list = chapters;
    final at = position;
    final i = chapterAt(list, at);
    if (i < 0) return;
    final back = i > 0 && at - list[i].start < _chapterRestart ? i - 1 : i;
    await seek(list[back].start);
  }

  /// Within this much of a chapter's start, previous goes to the one before.
  static const _chapterRestart = Duration(seconds: 3);

  SleepTimer? get sleep => _sleep;
  SleepTimer? _sleep;
  Timer? _sleepTimer;
  Timer? _saving;

  /// The furthest the loaded episode has played since it loaded.
  Duration _reached = Duration.zero;

  /// A stream that ends further than this before the episode's end
  /// dropped, rather than finished.
  static const _cutShort = Duration(minutes: 1);

  /// Where the loaded episode's stream last ended early. Loaded again, one
  /// that ends there once more is as long as that, whatever its feed says.
  Duration? _cutAt;
  static const _cutSame = Duration(seconds: 3);

  /// Where the loaded episode last played: [position] goes to zero when
  /// its source fails.
  Duration _at = Duration.zero;

  /// Where the next load starts instead of the saved position: where the
  /// episode was when its source failed.
  Duration? _resumeAt;

  /// Network failures since the episode last made progress.
  int _failures = 0;

  /// Tries at loading or playing through a network failure, waiting longer
  /// before each: connections that a network resets now and then (the
  /// TLS handshake, mostly) get through on the next try.
  static const _attempts = 4;
  static Duration _backoff(int failures) => Duration(seconds: 1 << (failures - 1));

  /// The next try at what the network stopped while it was to play, by itself:
  /// less and less often, for a while after [_stoppedAt].
  Timer? _again;
  Duration _againIn = _againFirst;
  DateTime? _stoppedAt;
  static const _againFirst = Duration(seconds: 5);
  static const _againLast = Duration(seconds: 40);
  static const _againFor = Duration(minutes: 5);

  /// A failure of the network on the way, which the next try may not meet.
  static bool _transient(Object e) => switch (e) {
    SoundException(:final transient) => transient,
    _ => transfer.passing(e),
  };

  /// What the stream server couldn't fetch behind [e], libmpv's word for it;
  /// [e] itself when there is nothing behind it.
  Object _cause(Object e, Source? source) => e is SoundException && source != null ? _streams.failure(source.sound) ?? e : e;

  void _listen() {
    _subscriptions
      ..add(_sound.changes.listen((_) {
        _reachedNow();
        _broadcast();
        notifyListeners();
      }))
      ..add(_sound.errors.listen(_playbackFailed))
      ..add(_sound.positionStream.listen((_) {
        _reachedNow();
        _lookAhead();
      }))
      ..add(_sound.playingStream.listen(_playingChanged))
      ..add(_sound.stateStream.listen((state) {
        if (state == SoundState.completed) unawaited(_finished());
      }))
      ..add(_sound.durationStream.listen((d) {
        final current = _current;
        if (current == null || d <= Duration.zero) return;
        if (current.duration == null || (current.duration! - d).abs() > const Duration(seconds: 2)) {
          _library.setDuration(current.id, d);
        }
        mediaItem.add(mediaItem.value?.copyWith(duration: d));
        notifyListeners();
      }));
    _library.addListener(_libraryChanged);
  }

  /// Where playback got to is kept while it plays: a source that fails takes
  /// its position with it.
  void _reachedNow() {
    if (_sound.state != SoundState.ready) return;
    final at = _sound.position;
    if (at > Duration.zero) _at = at;
    if (at > _reached) {
      _reached = at;
      _failures = 0;
    }
  }

  /// Near the end of the episode playing, looks up the stream of the YouTube
  /// episode that plays after it, so that one starts without the wait. It's
  /// the request the next episode makes anyway, sooner; at most one for each
  /// episode, so an end listened to over and over, or an Up Next changed in
  /// its last seconds, asks YouTube no more often.
  void _lookAhead() {
    if (_lookedAhead || !_prepared || !_sound.playing) return;
    final end = _sound.duration;
    if (end == null || (end - _sound.position) * (1 / _sound.speed) > _aheadBy) return;
    _lookedAhead = true;
    if (_sleep is SleepAtEnd) return;
    final next = _library.queue.firstOrNull ?? following;
    if (next == null || next.youtubeId == null || next.downloaded) return;
    final load = CancellationToken();
    final source = traced(_log, 'source for “${next.title}”, next', () => _find(next, _life.merge(load)));
    source.ignore();
    _ahead = (episode: next.id, at: DateTime.now(), load: load, source: source);
  }

  /// The sound's source failed while loaded: through a network
  /// failure it loads again where it was, and plays on if it was playing. So
  /// it does once after YouTube refused its stream, and the links that
  /// replaced it: loading, it takes whichever sound YouTube gives, where the
  /// stream could go on with the same one alone.
  void _playbackFailed(Object said) {
    final e = _cause(said, _source);
    // A load in flight, or about to be, tries again or reports on its own.
    if (_preparing != null || _current == null || !_prepared) return;
    if (e is MediaUnavailable ? _failures > 0 : !_transient(e) || _failures + 1 >= _attempts) {
      final playing = _sound.playing;
      _resumeAt = _at;
      _library.savePosition(_current!.id, _at, notify: true);
      // StreamServer already logged its own failure with the fetch stack.
      _failed(e, logged: !identical(e, said));
      if (playing) _tryLater();
      return;
    }
    unawaited(_recover(e));
  }

  Future<void> _recover(Object e) async {
    final episode = _current!;
    _failures++;
    _prepared = false;
    _resumeAt = _at;
    _loading = true;
    _log.info('Playback of episode ${episode.id} failed at $_at; loading again', e);
    notifyListeners();
    _broadcast();
    try {
      await Future<void>.delayed(_backoff(_failures)).asCancellable(_life);
    } on CancelledException {
      return;
    }
    // The listener moved on, or played it again, meanwhile.
    if (_current?.id != episode.id || _prepared || _preparing != null) {
      if (_preparing == null && _loading) {
        _loading = false;
        notifyListeners();
        _broadcast();
      }
      return;
    }
    final playing = _sound.playing;
    // Loaded, it plays on, unless the listener paused it meanwhile.
    if (!await _prepare() && playing && _current?.id == episode.id) _tryLater();
  }

  /// Keeps the loaded episode's row fresh (downloaded, renamed, played, added
  /// to a podcast of the listener's own).
  void _libraryChanged() {
    final current = _current;
    if (current == null) return;
    final fresh = _library.episode(current.id);
    if (fresh == null) {
      // Its place went with it: saving that would change the library again.
      _current = null;
      unawaited(stop());
      return;
    }
    _current = fresh;
    if (fresh.podcastId == current.podcastId) return;
    mediaItem.add(mediaItem.value?.copyWith(album: fresh.podcastTitle, artist: fresh.from));
    notifyListeners();
  }

  void _restore() {
    final id = _library.nowPlaying;
    final episode = id == null ? null : _library.episode(id);
    if (episode == null || episode.played) {
      if (id != null) _library.nowPlaying = null;
      return;
    }
    _current = episode;
    _prepared = false;
    mediaItem.add(_item(episode));
    _broadcast();
    notifyListeners();
  }

  /// Whether [episode] is the one loaded, here or in another show.
  bool holds(PodcastEpisode episode) => episode.same(_current);

  MediaItem _item(PodcastEpisode e) => MediaItem(
    id: '${e.id}',
    title: e.title,
    album: e.podcastTitle,
    artist: e.from,
    duration: e.duration,
    artUri: switch (e.artwork) {
      final url? => Uri.tryParse(url),
      null => null,
    },
  );

  /// Plays [episode] from [startAt] if given, else where the listener stopped
  /// in it (or the start if finished). Started on its show's page, listed
  /// [oldestFirst] or not, it plays on into the show's next ([following]),
  /// and the show keeps that order ([Podcast.inOrder]).
  Future<void> playEpisode(PodcastEpisode episode, {bool start = true, bool? oldestFirst, Duration? startAt}) async {
    final target = startAt != null && startAt > Duration.zero ? startAt : null;
    if (oldestFirst != null) _library.setPlayOrder(episode.podcastId, oldestFirst: oldestFirst);
    // Loaded or loading already: one load, one playback.
    if (_current?.id == episode.id && (_prepared || _preparing != null)) {
      if (oldestFirst != null) _showOrder = oldestFirst;
      if (target != null) await seek(target);
      if (start) await play();
      return;
    }
    _savePosition();
    // With the place just saved, if it's the same video in another show.
    final here = _library.episode(episode.id) ?? episode;
    if (_prepared && holds(here) && _source?.id == _sourceId(here)) {
      _showOrder = oldestFirst;
      _current = here;
      _library.nowPlaying = here.id;
      _library.dequeue(here.id);
      mediaItem.add(_item(here));
      notifyListeners();
      if (target != null) await seek(target);
      if (start) await play();
      return;
    }
    endJumps();
    _cancelLoad();
    _notLater();
    _showOrder = oldestFirst;
    _current = here;
    _prepared = false;
    _resumeAt = target;
    _failures = 0;
    _error = null;
    _chapters = const [];
    _source = null;
    _cutAt = null;
    _library.nowPlaying = episode.id;
    _library.dequeue(episode.id);
    mediaItem.add(_item(_current!));
    notifyListeners();
    if (start) await play();
  }

  /// The order of the show page the episode was started on (oldest first or
  /// not); null when it was started anywhere else, and then only Up Next
  /// plays after it, unless the listener goes through its show in order.
  /// Kept until the app closes.
  bool? _showOrder;

  /// Whether an episode's show plays on after it (podcasts.dart's
  /// playsAlone). Set where the account is.
  bool Function(PodcastEpisode episode) playsOn = (_) => true;

  /// What plays when the episode ends with Up Next empty: the next
  /// unplayed episode of its show, in the order its page listed them; or,
  /// started anywhere else, the next part of a show the listener goes
  /// through in order, as a series app plays the next episode.
  PodcastEpisode? get following {
    final current = _current;
    if (current == null || !playsOn(current)) return null;
    final oldestFirst = _showOrder ?? ((_library.podcast(current.podcastId)?.inOrder ?? false) ? true : null);
    if (oldestFirst == null) return null;
    final list = _library.episodes(current.podcastId, oldestFirst: oldestFirst);
    final at = list.indexWhere((e) => e.id == current.id);
    if (at < 0) return null;
    return list.skip(at + 1).where((e) => !e.played && e.live == null).firstOrNull;
  }

  /// Plays the first in Up Next, else [following]; false with neither.
  Future<bool> _playOn() async {
    if (_library.takeNext() case final next?) {
      await playEpisode(next);
      return true;
    }
    if (following case final next?) {
      await playEpisode(next, oldestFirst: _showOrder);
      return true;
    }
    return false;
  }

  /// Puts [_current] in the sound's player, or waits for the load already
  /// doing it. False when it can't play or another episode replaced it.
  Future<bool> _prepare() {
    final episode = _current;
    if (episode == null) return Future.value(false);
    if (_prepared) return Future.value(true);
    if (_preparing case final preparing?) return preparing;
    // A spent source's (the episode finished) stream.
    _load?.cancel();
    final ahead = _takeAhead(episode);
    final load = ahead?.load ?? CancellationToken();
    _load = load;
    final preparing = _loadEpisode(episode, load, ahead?.source);
    _preparing = preparing;
    return preparing;
  }

  /// Loads again, at [at] or where it was, what was loaded before the app
  /// slept: libmpv, refused the rest, would play on from elsewhere.
  Future<void> _awake([Duration? at]) async {
    final source = _source;
    if (!_prepared || source == null || await _streams.serves(source.sound)) return;
    if (!_prepared || !identical(source, _source)) return;
    _log.info('The app slept; loading again');
    _resumeAt = at ?? position;
    _prepared = false;
  }

  /// What [_lookAhead] looked up, when it's [episode]'s and still good; gone
  /// either way.
  ({CancellationToken load, Future<Source> source})? _takeAhead(PodcastEpisode episode) {
    final ahead = _ahead;
    _ahead = null;
    _lookedAhead = false;
    if (ahead == null) return null;
    if (ahead.episode == episode.id && _resumeAt == null && DateTime.now().difference(ahead.at) < _aheadFor) {
      return (load: ahead.load, source: ahead.source);
    }
    ahead.load.cancel();
    return null;
  }

  /// Cancels the load in flight, if any.
  void _cancelLoad() {
    _load?.cancel();
    _load = null;
    _preparing = null;
  }

  Future<bool> _loadEpisode(PodcastEpisode episode, CancellationToken load, Future<Source>? ahead) async {
    final token = _life.merge(load);
    _loading = true;
    _error = null;
    notifyListeners();
    _broadcast();
    // Loading again after the source failed: where it was, as it was.
    final resume = _resumeAt;
    _resumeAt = null;
    try {
      var fallback = false;
      for (var attempt = 1;; attempt++) {
        try {
          final from = resume ?? _startOf(episode);
          final source =
            (attempt == 1 ? await ahead?.then<Source?>((source) => source, onError: (_) => null) : null) ??
            await traced<Source>(_log, 'source for “${episode.title}”', () => _find(episode, token, from: from, fallback: fallback));
          // Checked right before the sound's player takes it, so only the
          // newest load ever reaches it.
          token.throwIfCancelled();
          if (resume == null) _reached = from;
          _at = from;
          // Heard again, a played episode is in progress again.
          if (episode.played) _library.setPlayed([episode.id], false);
          _source = source;
          await _sound.load(source.sound, from: from);
          token.throwIfCancelled();
          _prepared = true;
          unawaited(_findChapters(episode));
          return true;
        } catch (said, stack) {
          // A replaced load ends quietly: the sound's player interrupts
          // it when the next one's arrives.
          if (token.isCancelled) return false;
          final e = _cause(said, _source);
          if (e is MediaUnavailable && !fallback && episode.youtubeId != null) {
            fallback = true;
            _log.info('Loading episode ${episode.id} refused by YouTube; trying fallback client', e);
            continue;
          }
          // If the fallback client itself required sign-in after the primary
          // stream was refused, keep the original media refusal.
          final reported = fallback && e is SignInRequired ? const MediaUnavailable() : e;
          // The stream server has tried again already.
          final tried = !identical(e, said);
          if (tried || attempt >= _attempts || !_transient(reported)) {
            _resumeAt = resume;
            _failed(reported, stack: stack, logged: tried && identical(reported, e));
            return false;
          }
          _log.info('Loading episode ${episode.id} failed (try $attempt); trying again', reported);
          await Future<void>.delayed(_backoff(attempt)).asCancellable(token);
        }
      }
    } on CancelledException {
      return false;
    } finally {
      if (identical(_load, load)) {
        _preparing = null;
        if (!_prepared) _cancelLoad();
        _loading = false;
        notifyListeners();
        _broadcast();
      }
    }
  }

  /// Where [episode] starts when played: where the listener stopped in it, or
  /// at its start if they finished it.
  static Duration _startOf(PodcastEpisode episode) =>
    episode.played || (episode.duration != null && episode.duration! - episode.position < _nearEnd)
      ? Duration.zero
      : episode.position;

  /// The feed's file that [episode] plays on the tab it's on: with the
  /// picture, or without. Without it, a file of the sound alone is the least
  /// to fetch. Where there's none, or with the picture, HLS comes before a
  /// file wherever the players take it: it streams at the sharpness the
  /// network allows, and its sound alone rather than a whole video. Both tabs
  /// then play the same sound, so moving between them doesn't load it again.
  Enclosure? _enclosure(PodcastEpisode episode) {
    final audio = episode.audio;
    final video = episode.pictureVideoId == null && watches(episode) && canWatch(episode);
    if (!video && audio != null && !audio.isVideo) return audio;
    final videos = [for (final v in episode.videos) if (playsHls || !v.isHls) v];
    // The least of the files, for its sound: the picture is chosen apart.
    final files = videos.where((v) => !v.isHls).toList()..sort((a, b) => (a.height ?? 0).compareTo(b.height ?? 0));
    return videos.where((v) => v.isHls).firstOrNull ?? files.firstOrNull ?? audio;
  }

  /// What [episode] plays on the tab it's on: the [Source.id] of it.
  String? _sourceId(PodcastEpisode episode) {
    if (episode.pictureVideoId == null && watches(episode)) {
      if (_here(episode.videoPath) case final path?) return path;
      if (canWatch(episode)) return _enclosure(episode)?.url ?? _here(episode.downloadPath);
    }
    return _here(episode.downloadPath) ?? episode.youtubeId ?? _enclosure(episode)?.url;
  }

  /// The download at [path], unless it's on an SD card that's out: the
  /// episode streams until the card is back.
  String? _here(String? path) => path != null && _library.holds(path) ? path : null;

  /// Where [episode]'s sound comes from: its download, its feed's URL, or
  /// YouTube's stream, looked up now since YouTube's links expire; and its
  /// picture. [token] is the load's, so a replaced load stops fetching the
  /// stream too.
  Future<Source> _find(PodcastEpisode episode, CancellationToken token, {Duration? from, bool fallback = false}) async {
    for (final path in _library.downloadPaths(episode)) {
      if (await _library.stored(path).exists()) continue;
      // On an SD card taken out since the app last looked, it stays.
      await _library.lookForCard();
      if (_library.cardAway || await _library.stored(path).exists()) continue;
      if (path == episode.downloadPath) {
        _library.setDownload(episode.downloadId, DownloadState.none);
      } else {
        _library.forgetVideo(episode.downloadId);
      }
      return _find(_library.episode(episode.id)!, token, from: from, fallback: fallback);
    }
    final id = _sourceId(episode);
    if (id == null) throw StateError('This episode has no audio');
    final local = id == episode.videoPath || id == episode.downloadPath ? _library.stored(id) : null;
    final video = episode.pictureVideoId;
    final Future<List<Rendition>> Function()? pictures;
    if (_library.videoFile(episode) case final file? when video != null || local?.path == file.path) {
      // Deleted since, YouTube's.
      pictures = () async => video != null && !await file.exists()
        ? await _youtubePictures(video, token)
        : [Rendition(local: true, open: (_, _) => playable(file, token))];
    } else if (video != null) {
      pictures = () => _youtubePictures(video, token);
    } else {
      pictures = null;
    }
    if (local != null) return Source(id, await playable(local, token), pictures: pictures);
    if (id == episode.youtubeId) {
      // Listenjar's copy first, YouTube's while it has none.
      if (await stored(youTubeVideoUrl(id), token) case final url?) {
        _log.info('“${episode.title}” plays from Listenjar');
        return Source(id, url, pictures: pictures);
      }
      final playback = await _look(id, token, fallback: fallback);
      if (playback.publishedAt case final at?) {
        _library.fillVideoDetails(episode.id, title: null, description: playback.description, publishedAt: at);
      }
      final url = await _streams.serve(
        playback.audio,
        token,
        from: from ?? _startOf(episode),
        renew: ({required bool fallback}) async => (await _look(id, token, fresh: true, fallback: fallback)).audio,
      );
      return Source(id, url, pictures: pictures);
    }
    final enclosure = _enclosure(episode)!;
    final url = Uri.parse(enclosure.url);
    if (!enclosure.isVideo) return Source(id, url, pictures: pictures);
    if (enclosure.isHls) {
      final hls = await traced(_log, 'playlist $url', () => readHls(_http, url, token), describe: (h) => '${h.pictures.length} pictures');
      final soundUrl = await _streams.serveHls(hls.sound, token, from: from ?? _startOf(episode));
      return Source(
        id,
        soundUrl,
        pictures: hls.pictures.isEmpty
          ? null
          : () async => [
              for (final p in hls.pictures)
                Rendition(
                  width: p.width,
                  height: p.height,
                  fps: p.fps,
                  bitrate: p.bitrate,
                  codec: p.codec,
                  metered: !kIsWeb,
                  open: (own, at) => p.url == hls.sound
                    ? Future.value(soundUrl)
                    : _streams.serveHls(p.url, token.merge(own), from: at),
                ),
            ],
      );
    }
    final files = {for (final v in episode.videos) if (!v.isHls) v.url: v};
    final served = <String, Future<Uri>>{};
    Future<Uri> share(String url) => served[url] ??= _streams.share(Uri.parse(url), token);
    final duration = episode.duration?.inSeconds ?? 0;
    final sharpest = [...files.values]..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    return Source(
      id,
      await share(enclosure.url),
      pictures: () async => [
        for (final v in sharpest)
          Rendition(
            width: ((v.height ?? 0) * 16 / 9).round(),
            height: v.height ?? 0,
            bitrate: v.bitrate?.round() ?? (duration == 0 ? 0 : (v.bytes ?? 0) * 8 ~/ duration),
            metered: true,
            open: (_, _) => share(v.url),
          ),
      ],
    );
  }

  /// Where [episode]'s sound comes from, as it would play now, [from] a
  /// moment of it: what a quote's video cuts its stretch from
  /// (quote_video.dart). YouTube's stream is served until [token] is
  /// cancelled.
  Future<Uri> soundOf(PodcastEpisode episode, CancellationToken token, {Duration? from}) async =>
    (await _find(episode, token, from: from)).sound;

  Future<Playback> _look(String id, CancellationToken token, {bool fresh = false, bool fallback = false}) async {
    final lookup = token.merge(TimeoutCancellationToken(const Duration(seconds: 60)));
    final session = await _youtube.session(lookup);
    final (playback, reason) = await session.playback(id, lookup, fresh: fresh, fallback: fallback);
    if (playback == null) throw reason != null ? VideoUnavailable(reason) : StateError('YouTube won’t play this video');
    return playback;
  }

  /// The pictures of the video [id], while [token]'s load lasts. They stay on
  /// this device.
  Future<List<Rendition>> _youtubePictures(String id, CancellationToken token) async {
    final playback = await _look(id, token);
    Future<PictureStream> stream(Playback playback, PictureFormat format) async => (await _youtube.session(token)).picture(playback, format, token);
    return [
      for (final p in playback.pictures)
        if (playsCodec(p.codec)) Rendition(
          width: p.width,
          height: p.height,
          fps: p.fps,
          bitrate: p.bitrate,
          codec: p.codec,
          metered: true,
          open: (own, from) async {
            final both = token.merge(own);
            final current = await _look(id, both);
            final same = YouTube.samePicture(current, p);
            if (same == null) throw const MediaUnavailable();
            return _streams.serve(
              await stream(current, same),
              both,
              from: from,
              renew: ({required bool fallback}) async {
                final fresh = await _look(id, both, fresh: true, fallback: fallback);
                final same = YouTube.samePicture(fresh, p);
                if (same == null) throw const MediaUnavailable();
                return stream(fresh, same);
              },
            );
          },
        ),
    ];
  }

  /// [episode]'s chapters, once it loads: its download's own; else, for a
  /// YouTube video YouTube streams (or a download without them), YouTube's,
  /// kept on this device once found, and for any other episode its stream's
  /// own, read with range requests: a Listenjar RSS episode's are baked
  /// into its upload (faststart.dart), so YouTube isn't asked for them.
  /// Without any of those, the ones its show notes list; for a podcast
  /// episode those show at once, until its audio's own are read.
  Future<void> _findChapters(PodcastEpisode episode) async {
    // Loaded again (it finished, and plays again): already found.
    if (_chapters.isNotEmpty) return;
    var chapters = const <Chapter>[];
    final streamed = episode.youtubeId != null && !episode.downloaded;
    final written = streamed ? const <Chapter>[] : notesChapters(_library.description(episode.id));
    if (written.isNotEmpty && episode.videoId == null && _current?.id == episode.id) {
      _chapters = written;
      notifyListeners();
    }
    try {
      if (_library.downloadFile(episode) case final file?) {
        chapters = await traced(_log, 'chapters in ${file.path}', () => fileChapters(file), describe: (c) => '${c.length} chapters');
      }
      if (chapters.isEmpty) {
        final token = _life.merge(TimeoutCancellationToken(const Duration(seconds: 60)));
        if (episode.youtubeId case final id?) {
          chapters = await _youtubeChapters(episode, id, token);
        } else if (episode.audio case final audio? when !episode.downloaded && !audio.isHls) {
          final url = Uri.parse(audio.url);
          chapters = await traced(_log, 'chapters in ${url.host}${url.path}', () => streamChapters(_http, url, token), describe: (c) => '${c.length} chapters');
        }
      }
    } catch (e) {
      // Without chapters it plays the same.
      _log.fine('No chapters for episode ${episode.id}', e);
    }
    if (chapters.isEmpty) chapters = written;
    if (_current?.id != episode.id || chapters.isEmpty) return;
    _chapters = chapters;
    notifyListeners();
  }

  /// The YouTube video [id]'s chapters: kept on this device, or asked of
  /// YouTube and kept once it answers: for good, or for a while when it says
  /// there are none ([Library.noChaptersFor]). Its description comes with
  /// them, for an episode that has none yet. Where YouTube turns this device
  /// away, and always in a browser, whose requests leave from Listenjar's
  /// server, listenjar.com reads them ([siteChapters]).
  Future<List<Chapter>> _youtubeChapters(PodcastEpisode episode, String id, CancellationToken token) async {
    final kept = _library.youtubeChapters(id);
    final complete = _library.description(episode.id).isNotEmpty && episode.publishedAt != null && episode.publishedWithin == null;
    if (kept != null && (kIsWeb || complete)) return kept;
    Future<List<Chapter>> fromSite() async {
      final found = await traced(_log, 'chapters of $id from listenjar.com', () => siteChapters(id, token), describe: (c) => '${c.length} chapters');
      _library.keepYouTubeChapters(id, found);
      return found;
    }

    if (kIsWeb) return fromSite();
    final VideoDetails? found;
    try {
      final session = await _youtube.session(token);
      found = await traced(
        _log,
        'details of $id',
        () => session.details(id, token, chapters: kept == null),
        describe: (d) => '${d?.chapters.length} chapters',
      );
    } catch (e) {
      _log.fine('Chapters for $id: YouTube said nothing', e);
      return kept ?? await fromSite();
    }
    if (found == null) return kept ?? const [];
    _library.fillVideoDetails(episode.id, title: found.title, description: found.description, publishedAt: found.publishedAt);
    if (kept == null) _library.keepYouTubeChapters(id, found.chapters);
    return kept ?? found.chapters;
  }

  /// The episode doesn't play: the next play loads it again.
  void _failed(Object e, {StackTrace? stack, bool logged = false}) {
    _error = e;
    _loading = false;
    _prepared = false;
    if (logged) {
      _log.info('Playback failed: $e');
    } else {
      _log.warning('Playback failed', e, stack);
    }
    unawaited(_sound.pause());
    notifyListeners();
    _broadcast();
  }

  /// The listener signed in to YouTube: what asked for that is up for another
  /// play.
  void signedInToYouTube() {
    if (!wantsYouTube(_error)) return;
    _error = null;
    notifyListeners();
    _broadcast();
  }

  /// Plays what the network stopped once it's back, unless the listener does
  /// anything else first.
  void _tryLater() {
    final e = _error;
    if (e == null || !_transient(e) || (_again?.isActive ?? false)) return;
    final now = DateTime.now();
    if (now.difference(_stoppedAt ??= now) > _againFor) return;
    _again = Timer(_againIn, () => unawaited(_play()));
    _againIn = _againIn * 2 < _againLast ? _againIn * 2 : _againLast;
  }

  void _notLater() {
    _again?.cancel();
    _again = null;
    _againIn = _againFirst;
    _stoppedAt = null;
  }

  /// The app was in the background, and may have been asleep there: its
  /// connections may be gone, and what plays, or the network stopped, plays
  /// on.
  Future<void> wake() async {
    closeIdle(_http);
    unawaited(_sound.wake());
    if (!playing && !(_again?.isActive ?? false)) return;
    _again?.cancel();
    await _play();
  }

  void _playingChanged(bool playing) {
    _saving?.cancel();
    if (playing) {
      _saving = Timer.periodic(_saveEvery, (_) => _savePosition());
    } else {
      _savePosition(notify: true);
    }
    notifyListeners();
  }

  void _savePosition({bool notify = false}) {
    final current = _current;
    if (current == null || !_prepared || current.played) return;
    final position = _sound.position;
    if (position <= Duration.zero) return;
    _library.savePosition(current.id, position, notify: notify);
  }

  /// The episode ended: it's played, its download may go, and Up Next (or
  /// its show's next) plays on unless the sleep timer was waiting for the
  /// end. With nothing next (or at the sleep timer's end), Now Playing clears.
  Future<void> _finished() async {
    final done = _current;
    // Else another is on its way, and what it replaces ran dry.
    if (done == null || !_prepared) return;
    _saving?.cancel();
    // The source is spent: the next play loads it again.
    _prepared = false;
    final end = _sound.duration ?? done.duration;
    final cutAt = _cutAt;
    final again = cutAt != null && _reached - cutAt <= _cutSame;
    // The network ended it, however often it does so there.
    final lost = _source != null && _streams.failure(_source!.sound) != null;
    if (end != null && end - _reached > _cutShort && (lost || !again)) {
      _cutAt = _reached;
      _library.savePosition(done.id, _reached, notify: true);
      _prepared = true;
      _playbackFailed(const SoundException('The sound stopped early', transient: true));
      return;
    }
    _library.setPlayed([done.id], true);
    playedToEnd();
    // Settings, Storage: a played download may go now.
    await tidyDownloads(_library, _downloads);
    if (_current?.id != done.id) return;
    if (_sleep is SleepAtEnd) {
      setSleep(null);
      await stop();
      return;
    }
    if (!await _playOn()) await stop();
  }

  @override
  Future<void> play() async {
    if (_current == null) {
      final next = _library.takeNext();
      if (next == null) return;
      return playEpisode(next);
    }
    _notLater();
    await _play();
  }

  Future<void> _play() async {
    final episode = _current?.id;
    await _awake();
    if (!await _prepare()) {
      if (_current?.id == episode) _tryLater();
      return;
    }
    _notLater();
    // Resolves when playback stops, not when it starts.
    unawaited(_sound.play());
  }

  @override
  Future<void> pause() {
    _notLater();
    return _sound.pause();
  }

  Future<void> toggle() => playing ? pause() : play();

  @override
  Future<void> seek(Duration position) {
    endJumps();
    return _seek(position);
  }

  /// [position], or the episode's start or end where it's past them.
  Duration _within(Duration position) {
    final end = duration;
    return position < Duration.zero ? Duration.zero : (end != null && position > end ? end : position);
  }

  /// Where the last seek goes, until it's there: a jump starts from it.
  Duration? _going;

  Future<void> _seek(Duration position) async {
    final to = _going = _within(position);
    try {
      await _awake(to);
      if (!_prepared && !await _prepare()) return;
      // Loaded, the episode's end is known.
      final clamped = _within(position);
      // There, if getting there fails.
      _at = clamped;
      if (_source case final source?) _streams.jump(source.sound, clamped);
      await _sound.seek(clamped, until: alongside(clamped));
      _savePosition();
    } finally {
      if (_going == to) _going = null;
    }
  }

  @override
  Future<void> fastForward() => _skip(_library.settings.skipForward);

  @override
  Future<void> rewind() => _skip(-_library.settings.skipBack);

  /// Goes to where [tenths] tenths of the episode are behind the listener, as
  /// a click there on the seek bar does: 0 is its start, 5 its middle.
  Future<void> goToTenth(int tenths) async {
    // Loaded first: until then its length may be unknown.
    if (!_prepared && !await _prepare()) return;
    final length = duration;
    if (length == null && tenths > 0) return;
    _show(const Went());
    await _seek((length ?? Duration.zero) * (tenths / 10));
  }

  /// The listener's last jump: skips within [_jumpsRest] of the one before
  /// are added up. Null once they rest, or have a hand on a seek bar.
  ValueListenable<Jump?> get jumped => _jumped;
  final _jumped = ValueNotifier<Jump?>(null);
  Timer? _jumpsEnd;
  static const _jumpsRest = Duration(milliseconds: 1200);

  void _show(Jump jump) {
    _jumped.value = jump;
    _jumpsEnd?.cancel();
    _jumpsEnd = Timer(_jumpsRest, endJumps);
  }

  /// Skips [by] from where the episode is, or is still on its way to, no
  /// further than its start or end.
  Future<void> _skip(Duration by) async {
    // Loaded first: until then nobody knows where it is.
    if (!_prepared && !await _prepare()) return;
    final from = _going ?? position;
    final to = _within(from + by);
    final before = switch (_jumped.value) {
      Skips(:final by) => by,
      Went() || null => Duration.zero,
    };
    _show(Skips(before + (to - from)));
    await _seek(to);
  }

  /// The listener has gone on to something else.
  void endJumps() {
    _jumpsEnd?.cancel();
    _jumped.value = null;
  }

  @override
  Future<void> skipToNext() async {
    if (_library.settings.remoteSkips) return fastForward();
    return playNext();
  }

  @override
  Future<void> skipToPrevious() async {
    if (_library.settings.remoteSkips) return rewind();
    return seek(Duration.zero);
  }

  /// Leaves the episode for the first one in Up Next, else its show's next.
  Future<void> playNext() async {
    final current = _current;
    final ended = current != null && duration != null && duration! - position < _nearEnd;
    if (ended) _library.setPlayed([current.id], true);
    if (!await _playOn() && ended) await stop();
  }

  @override
  Future<void> stop() async {
    _savePosition(notify: true);
    endJumps();
    _cancelLoad();
    _notLater();
    _ahead?.load.cancel();
    _ahead = null;
    await _sound.stop();
    _current = null;
    _source = null;
    _chapters = const [];
    _prepared = false;
    _resumeAt = null;
    _cutAt = null;
    _showOrder = null;
    _library.nowPlaying = null;
    mediaItem.add(null);
    setSleep(null);
    notifyListeners();
    _broadcast();
  }

  @override
  Future<void> setSpeed(double speed) async {
    final s = speed.clamp(0.5, 3.0).toDouble();
    await _sound.setSpeed(s);
    _library.updateSettings(_library.settings.copyWith(speed: s));
    notifyListeners();
    _broadcast();
  }

  /// Marks the episode loaded as played and moves on.
  Future<void> markPlayedAndNext() async {
    final current = _current;
    if (current == null) return;
    _library.setPlayed([current.id], true);
    await tidyDownloads(_library, _downloads);
    if (_current?.id != current.id) return;
    if (!await _playOn()) await stop();
  }

  // The sleep timer.

  void setSleep(SleepTimer? timer) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    _fadeLevel = 1;
    unawaited(_applyVolume());
    _sleep = timer;
    if (timer case SleepAt(:final at)) {
      _sleepTimer = Timer.periodic(const Duration(seconds: 1), (_) => _tick(at));
    }
    notifyListeners();
  }

  /// Adds time to a running timer, as a listener drifting off does.
  void extendSleep(Duration more) {
    if (_sleep case SleepAt(:final at, :final length)) {
      final from = at.isBefore(DateTime.now()) ? DateTime.now() : at;
      setSleep(SleepAt(from.add(more), length + more));
    }
  }

  void _tick(DateTime at) {
    final left = at.difference(DateTime.now());
    if (left <= Duration.zero) {
      setSleep(null);
      // Back to the listener's volume once paused, not at once.
      _fadeLevel = 0;
      unawaited(_applyVolume());
      unawaited(pause().then((_) {
        _fadeLevel = 1;
        return _applyVolume();
      }));
      return;
    }
    if (left < _fade && playing) {
      _fadeLevel = left.inMilliseconds / _fade.inMilliseconds;
      unawaited(_applyVolume());
    }
    notifyListeners();
  }

  /// What the system's controls show and offer.
  void _broadcast() {
    final playing = _sound.playing;
    final state = switch (_sound.state) {
      _ when _loading => AudioProcessingState.loading,
      _ when _error != null => AudioProcessingState.error,
      SoundState.idle => _current == null ? AudioProcessingState.idle : AudioProcessingState.ready,
      SoundState.loading => AudioProcessingState.loading,
      SoundState.buffering => AudioProcessingState.buffering,
      SoundState.ready => AudioProcessingState.ready,
      SoundState.completed => AudioProcessingState.completed,
    };
    playbackState.add(PlaybackState(
      controls: [
        MediaControl.rewind,
        if (playing) MediaControl.pause else MediaControl.play,
        MediaControl.fastForward,
      ],
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward,
        MediaAction.skipToNext,
        MediaAction.skipToPrevious,
      },
      androidCompactActionIndices: const [0, 1, 2],
      processingState: state,
      playing: playing,
      updatePosition: _sound.position,
      bufferedPosition: _sound.buffered,
      speed: _sound.speed,
      errorMessage: _error?.toString(),
    ));
  }

  // The system's other requests.

  @override
  Future<void> onTaskRemoved() async {
    // Swiped away on Android while paused: nothing left to keep running.
    if (!playing) await stop();
  }

  @override
  Future<void> click([MediaButton button = MediaButton.media]) async {
    switch (button) {
      case MediaButton.media:
        await toggle();
      case MediaButton.next:
        await skipToNext();
      case MediaButton.previous:
        await skipToPrevious();
    }
  }

  @override
  Future<void> dispose() async {
    if (identical(playbackPlayerSnapshot, _diagnostics)) playbackPlayerSnapshot = null;
    _savePosition();
    _life.cancel();
    _saving?.cancel();
    _sleepTimer?.cancel();
    _notLater();
    _library.removeListener(_libraryChanged);
    for (final s in _subscriptions) {
      await s.cancel();
    }
    await _windows?.dispose();
    await _sound.dispose();
    _http.close(force: true);
    super.dispose();
  }
}
