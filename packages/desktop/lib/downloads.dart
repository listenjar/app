// Episodes kept on the device to play offline, in `episodes/` under the app's
// support directory: the sound, and the picture too when the listener wants
// it. A feed's video has both in one file; a YouTube video's picture is a
// file of its own, which never leaves the device. A feed's file downloads
// through background_downloader, which goes on while the app is in the
// background (URLSession on iOS, WorkManager on Android) and resumes after a
// restart; in a browser, which has no such downloader, in the app, into one
// of the browser's own files ([Downloads._feedFile]). A YouTube video
// downloads in the app, in the 1 MiB ranges
// YouTube's media servers expect (transfer.dart, the sync's own downloader),
// and resumes the same way. The library (library.dart) keeps each episode's
// state; this file only moves bytes, and deletes them again when the
// listener's storage rules say so ([tidyDownloads]). A YouTube video in
// several shows downloads once, for the episode it was first downloaded as
// ([PodcastEpisode.downloadId]). No widgets here.
import 'dart:async';
import 'dart:io' hide Platform;
import 'dart:math';
import 'dart:ui' show PlatformDispatcher;

import 'package:background_downloader/background_downloader.dart';
import 'package:cancellation_token/cancellation_token.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

import 'backups.dart' if (dart.library.js_interop) 'backups_web.dart';
import 'card.dart';
import 'download_records.dart';
import 'faststart.dart';
import 'library.dart';
import 'log.dart';
import 'net.dart' as net;
import 'os.dart';
import 'picture.dart' show playsCodec;
import 'rss.dart' show Enclosure, userAgent;
import 'transfer.dart' as transfer;
import 'youtube.dart';

final _log = Logger('downloads');
final _storageLog = Logger('storage');

/// How often the storage rules run while the app is open, besides after
/// each change they depend on.
const _tidyEvery = Duration(hours: 1);

const _group = 'episodes';
const _folder = 'episodes';

/// Where YouTube's downloads, and a browser's, are until they're done.
const _offline = 'offline';

/// What its sound takes of a download with the picture, about.
const _soundShare = 0.1;

/// Ends the name of a file that has a picture.
const _videoMark = '-video';

/// What a download waiting for YouTube to process a live stream that just
/// ended says, while it waits ([Downloads._waitForYouTube]).
const processingNote = 'Downloads once YouTube finishes processing it';

/// How often downloads waiting for YouTube to process a stream ask again,
/// while the app is open; opening it asks too.
const _processingEvery = Duration(minutes: 20);

final class Downloads {
  Downloads(this._library, this._youtube);

  final Library _library;
  final YouTubeService _youtube;

  /// Whether the listener's plan downloads an episode (podcasts.dart's
  /// mayDownload), once it's known. Set where the account is.
  Future<bool> Function(PodcastEpisode episode, {required bool video}) mayDownload = (_, {required video}) async => true;

  final _http = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  final _life = CancellationToken();

  /// Told of each episode once all of it is downloaded: its transcript
  /// comes to stay with it. Set where that's known.
  void Function(PodcastEpisode episode) downloaded = (_) {};

  /// YouTube downloads in flight, by episode.
  final _youtubeRunning = <int, CancellationToken>{};
  transfer.Journal? _journal;
  Future<transfer.Journal>? _opening;
  StreamSubscription<TaskUpdate>? _updates;
  Timer? _tidyTimer;
  Timer? _processingTimer;

  /// Library writes for progress, at most this often per episode.
  final _lastProgress = <int, DateTime>{};

  bool get _mobile => Platform.isAndroid || Platform.isIOS;

  /// Picks up downloads the system finished or the app left running.
  Future<void> start() async {
    for (final folder in [_folder, _offline]) {
      await unbacked(Directory('${_library.directory.path}/$folder'));
    }
    await transfer.Journal.partials(Directory('${_library.directory.path}/$_offline'), _offline);
    // A browser has no downloader under the app: every download runs here.
    if (!kIsWeb) {
      await settleDownloadRecords();
      _updates = FileDownloader().updates.listen(_update);
      await FileDownloader().start(autoCleanDatabase: true);
    }
    for (final episode in _library.unfinishedDownloads()) {
      unawaited(_resume(episode));
    }
    _tidyTimer ??= Timer.periodic(_tidyEvery, (_) {
      unawaited(tidyDownloads(_library, this));
      unawaited(settleDownloads(_library));
    });
    // Before the rules run: they wait for a card that's out.
    await _library.lookForCard();
    await tidyDownloads(_library, this);
    await settleDownloads(_library);
  }

  /// Whether downloading [episode] gets its picture too, unless the listener
  /// says otherwise.
  bool withVideo(PodcastEpisode episode) =>
    episode.videoDownloads && (episode.downloadVideo || _library.settings.downloadVideo);

  /// Goes on with a download the app left running, unless the system has it
  /// or there's no plan for it any more.
  Future<void> _resume(PodcastEpisode episode) async {
    if (!kIsWeb && (episode.downloaded ? episode.pictureVideoId : episode.youtubeId) == null) {
      // A feed's: the system's own, unless what came finished and the
      // picture after it hadn't started.
      if (!episode.downloaded) return;
      if (await FileDownloader().taskForId(_taskId(episode.id, video: true)) != null) return;
    }
    if (await mayDownload(episode, video: episode.downloadVideo)) return _next(episode.id);
    _library.setDownload(episode.id, DownloadState.failed, error: 'Downloading from YouTube takes a plan');
  }

  /// Downloads [episode], or the picture of one that has its sound already,
  /// with the picture as [video] says or the listener has it in Settings;
  /// [automatic] ones wait for Wi-Fi on a phone when the listener asked.
  Future<void> download(PodcastEpisode episode, {bool? video, bool automatic = false}) async {
    if (episode.live != null) return;
    final picture = (video ?? withVideo(episode)) && episode.videoDownloads;
    if (!await mayDownload(episode, video: picture)) return;
    episode = _holder(episode);
    if (_running(episode)) {
      // Its sound is on the way: the picture comes after it.
      if (picture) _library.setDownload(episode.id, episode.downloadState, video: true);
      return;
    }
    if (episode.downloaded && (!picture || episode.videoPath != null)) return;
    _library.setDownload(episode.id, DownloadState.queued, progress: 0, video: picture);
    await _next(episode.id, automatic: automatic);
  }

  /// The episode whose download [episode]'s is, as it is now.
  PodcastEpisode _holder(PodcastEpisode episode) {
    final now = _library.episode(episode.id) ?? episode;
    return now.downloadId == now.id ? now : _library.episode(now.downloadId) ?? now;
  }

  bool _running(PodcastEpisode episode) =>
    episode.downloadState == DownloadState.downloading || episode.downloadState == DownloadState.queued;

  /// Downloads what [id] still lacks: its sound, then its picture if it's to
  /// have one.
  Future<void> _next(int id, {bool automatic = false}) async {
    // What just landed in the folder is marked too (backups.dart).
    await unbacked(Directory('${_library.directory.path}/$_folder'));
    final episode = _library.episode(id);
    if (episode == null) return;
    final picture = episode.downloadVideo && episode.videoPath == null && episode.videoDownloads;
    if (episode.downloaded && !picture) {
      final was = episode.downloadState;
      _library.setDownload(id, DownloadState.done, progress: 1);
      unawaited(tidyDownloads(_library, this));
      unawaited(settleDownloads(_library));
      if (was != DownloadState.done) downloaded(episode);
      return;
    }
    if (!episode.downloaded && episode.youtubeId != null) return _inApp(episode, _youtubeSound);
    if (picture && episode.pictureVideoId != null && episode.downloaded) return _inApp(episode, _youtubePicture);
    // A video has the sound too.
    final file = picture && episode.pictureVideoId == null ? episode.pictureFile : episode.soundFile;
    if (file == null) {
      _library.setDownload(id, DownloadState.failed, error: 'This episode only streams: there’s no file to download');
      return;
    }
    if (kIsWeb) return _inApp(episode, (episode, journal, token) => _feedFile(episode, file, journal, token));
    final task = DownloadTask(
      taskId: _taskId(id, video: file.isVideo),
      url: file.url,
      filename: '$id${file.isVideo ? _videoMark : ''}${_extension(file.url, file.type)}',
      directory: _folder,
      baseDirectory: BaseDirectory.applicationSupport,
      group: _group,
      headers: const {'User-Agent': userAgent},
      updates: Updates.statusAndProgress,
      requiresWiFi: automatic && _mobile && _library.settings.wifiOnly,
      retries: 3,
      allowPause: true,
      displayName: episode.title,
      metaData: '$id',
    );
    if (!await FileDownloader().enqueue(task)) {
      _library.setDownload(id, DownloadState.failed, error: 'Couldn’t start the download');
    }
  }

  /// New episodes of shows set to download them.
  Future<void> downloadNew(Iterable<PodcastEpisode> episodes) async {
    for (final e in episodes) {
      final show = _library.podcast(e.podcastId);
      if (show == null || !show.followed) continue;
      if (_library.settings.autoDownload || show.autoDownload) await download(e, automatic: true);
    }
  }

  /// Stops [episode]'s download; the sound stays, if what was still coming
  /// is its picture.
  Future<void> cancel(PodcastEpisode episode) async {
    final now = _holder(episode);
    if (!now.downloaded) return delete(now);
    await _stop(now);
    _library.setDownload(now.id, DownloadState.done, video: false, progress: 1);
  }

  /// Stops [episode]'s download, if running, and deletes what it saved.
  Future<void> delete(PodcastEpisode episode) async {
    final holder = _holder(episode);
    await _stop(holder);
    await deleteFiles(_library.downloadPaths(_library.episode(holder.id) ?? holder));
    _library.setDownload(holder.id, DownloadState.none);
  }

  /// [episode] leaves the library: its download goes too, unless the same
  /// video is in another show the listener follows, whose it is from then on.
  Future<void> leave(PodcastEpisode episode) async {
    final now = _library.episode(episode.id);
    if (now == null || now.downloadId != now.id) return;
    final heir = _library.downloadHeir(now);
    if (heir == null) return delete(now);
    // Files go by their episode's id, which another may have later.
    Future<String?> move(String? path, String mark) async {
      if (path == null) return null;
      final to = '$_folder/${heir.id}$mark${path.substring(path.lastIndexOf('.'))}';
      final file = _library.stored(path);
      await file.rename('${file.parent.parent.path}/$to');
      return to;
    }

    try {
      final one = now.videoPath == now.downloadPath;
      final sound = await move(now.downloadPath, one ? _videoMark : '');
      final video = one ? sound : await move(now.videoPath, _videoMark);
      _library.handDownload(now.id, heir.id, (sound: sound, video: video));
    } on FileSystemException catch (e) {
      _log.warning('Couldn’t keep the download of ${now.id} for ${heir.id}', e);
      await delete(now);
    }
  }

  Future<void> _stop(PodcastEpisode episode) async {
    _youtubeRunning.remove(episode.id)?.cancel();
    // Opened for it if need be: what an earlier run left is deleted too.
    final journal = await _openJournal();
    for (final video in const [false, true]) {
      if (episode.youtubeId == null && !kIsWeb) await FileDownloader().cancelTaskWithId(_taskId(episode.id, video: video));
      await journal.forget(_youtubeKey(episode.id, video: video));
    }
  }

  /// Deletes files left behind by a show the listener stopped following.
  Future<void> deleteFiles(Iterable<String> relativePaths) async {
    for (final path in relativePaths) {
      final file = _library.stored(path);
      if (await file.exists()) await file.delete();
    }
  }

  String _taskId(int episode, {required bool video}) => 'episode-$episode${video ? _videoMark : ''}';

  String _extension(String url, String? type) {
    final path = Uri.tryParse(url)?.path.toLowerCase() ?? '';
    final dot = path.lastIndexOf('.');
    if (dot != -1 && path.length - dot <= 5) return path.substring(dot);
    return switch (type) {
      'audio/mp4' || 'audio/x-m4a' || 'audio/m4a' || 'audio/aac' => '.m4a',
      'audio/ogg' || 'audio/opus' => '.ogg',
      final type? when type.startsWith('video/') => '.mp4',
      _ => '.mp3',
    };
  }

  void _update(TaskUpdate update) {
    final id = int.tryParse(update.task.metaData);
    if (id == null) return;
    final video = update.task.filename.contains('$_videoMark.');
    switch (update) {
      case TaskStatusUpdate(:final status, :final exception):
        switch (status) {
          case TaskStatus.enqueued || TaskStatus.waitingToRetry || TaskStatus.paused:
            _library.setDownload(id, DownloadState.queued);
          case TaskStatus.running:
            _library.setDownload(id, DownloadState.downloading);
          case TaskStatus.complete:
            final path = '$_folder/${update.task.filename}';
            _library.setDownload(
              id,
              DownloadState.downloading,
              path: _library.episode(id)?.downloaded ?? false ? null : path,
              videoPath: video ? path : null,
            );
            unawaited(_next(id));
          case TaskStatus.notFound:
            _library.setDownload(id, DownloadState.failed, error: 'The episode’s ${video ? 'video' : 'audio'} is gone (HTTP 404)');
          case TaskStatus.failed:
            _library.setDownload(id, DownloadState.failed, error: exception?.description ?? 'The download failed');
          case TaskStatus.canceled:
            final kept = _library.episode(id)?.downloaded ?? false;
            _library.setDownload(id, kept ? DownloadState.done : DownloadState.none);
        }
      case TaskProgressUpdate(:final progress) when progress >= 0:
        _progress(id, progress);
      case TaskProgressUpdate():
        break;
    }
  }

  /// Saves progress quietly, and shows it a few times a second at most.
  void _progress(int episode, double progress) {
    final now = DateTime.now();
    final last = _lastProgress[episode];
    final show = last == null || now.difference(last) > const Duration(milliseconds: 400);
    if (show) _lastProgress[episode] = now;
    _library.setDownload(episode, DownloadState.downloading, progress: progress, notify: show);
  }

  String _youtubeKey(int episode, {required bool video}) => 'episode-$episode${video ? _videoMark : ''}';

  Future<transfer.Journal> _openJournal() =>
    _opening ??= transfer.Journal.open(Directory('${_library.directory.path}/$_offline'), _offline).then((journal) => _journal = journal);

  /// Runs [part] of [episode]'s download here in the app (from YouTube, or
  /// in a browser from its feed too), and then what's left of it. It goes
  /// into this device's files and nowhere else.
  Future<void> _inApp(
    PodcastEpisode episode,
    Future<void> Function(PodcastEpisode episode, transfer.Journal journal, CancellationToken token) part,
  ) async {
    if (_youtubeRunning.containsKey(episode.id)) return;
    final token = CancellationToken();
    _youtubeRunning[episode.id] = token;
    try {
      final journal = await _openJournal();
      await unbacked(Directory('${_library.directory.path}/$_folder'));
      await part(episode, journal, _life.merge(token));
    } on CancelledException {
      // Deleted, or the app is closing; a restart resumes the latter.
      return;
    } catch (e, stack) {
      if (e case VideoUnavailable(reason: processingReason)) {
        _log.info('Download of ${episode.id} waits for YouTube to process the stream');
        _library.setDownload(episode.id, DownloadState.queued, error: processingNote);
        _waitForYouTube();
        return;
      }
      _log.warning('Download of ${episode.id} failed', e, stack);
      _library.setDownload(episode.id, DownloadState.failed, error: e is StateError ? e.message : '$e');
      return;
    } finally {
      if (identical(_youtubeRunning[episode.id], token)) _youtubeRunning.remove(episode.id);
    }
    unawaited(_next(episode.id));
  }

  /// A feed's [file], in a browser: fetched through the app's own HttpClient,
  /// which knows each host's way out (web/http.dart), a chunk at a time into
  /// one of the browser's files (web/big_files.dart), so no more of it is in
  /// memory than is on its way to the disk. One that's cut short starts
  /// over.
  Future<void> _feedFile(PodcastEpisode episode, Enclosure file, transfer.Journal journal, CancellationToken token) async {
    _library.setDownload(episode.id, DownloadState.downloading);
    final what = file.isVideo ? 'video' : 'audio';
    final response = await net.get(_http, Uri.parse(file.url), const {HttpHeaders.userAgentHeader: userAgent}, token);
    final chunks = StreamIterator(net.audible(_http, response));
    final key = _youtubeKey(episode.id, video: file.isVideo);
    final part = journal.file(key);
    try {
      if (response.statusCode == HttpStatus.notFound) throw StateError('The episode’s $what is gone (HTTP 404)');
      if (response.statusCode != HttpStatus.ok) throw transfer.TransferStatusException('The episode’s $what', response.statusCode);
      final total = response.contentLength;
      final out = await part.open(mode: FileMode.write);
      var done = 0;
      try {
        while (await chunks.moveNext().asCancellable(token)) {
          await out.writeFrom(chunks.current);
          done += chunks.current.length;
          if (total > 0) _progress(episode.id, done / total);
        }
      } finally {
        await out.close();
      }
      if (total > 0 && done != total) throw const HttpException('The download was cut short');
    } finally {
      await chunks.cancel();
    }
    final path = '$_folder/${episode.id}${file.isVideo ? _videoMark : ''}${_extension(file.url, file.type)}';
    await part.rename('${_library.directory.path}/$path');
    _library.setDownload(
      episode.id,
      DownloadState.downloading,
      path: _library.episode(episode.id)?.downloaded ?? false ? null : path,
      videoPath: file.isVideo ? path : null,
    );
  }

  Future<void> _youtubeSound(PodcastEpisode episode, transfer.Journal journal, CancellationToken token) async {
    final id = episode.youtubeId!;
    final session = await _youtube.session(token);
    final (media, reason) = await session.media(id, channel: false, token: token);
    if (reason == processingReason) throw const VideoUnavailable(processingReason);
    if (media == null) throw reason != null ? VideoUnavailable(reason) : StateError('YouTube won’t give this video’s audio');
    _library.fillVideoDetails(episode.id, title: media.title, description: media.description, publishedAt: media.publishedAt);
    // Chapters are best-effort so a refusal never stops an offline download.
    if (_library.youtubeChapters(id) == null) {
      try {
        if (await session.chapters(id, token) case final found?) _library.keepYouTubeChapters(id, found);
      } on CancelledException {
        rethrow;
      } catch (e) {
        _log.fine('No chapters for downloaded video $id', e);
      }
    }
    _library.setDownload(episode.id, DownloadState.downloading);
    final key = _youtubeKey(episode.id, video: false);
    File part;
    while (true) {
      try {
        part = await transfer.download(_http, journal, key, media.audio, _share(episode.id, 0, _soundShare), token);
        break;
      } on MediaUnavailable {
        if (!await session.fallback(media, token)) rethrow;
      }
    }
    final name = '${episode.id}${media.contentType == 'audio/webm' ? '.webm' : '.m4a'}';
    // A regular M4A rather than YouTube's fragments (faststart.dart), which
    // other apps and the system's players play at twice the length.
    File? rewritten;
    if (media.contentType == 'audio/mp4') {
      try {
        rewritten = await faststart(part, token);
      } on NotRewritable {
        // libmpv plays the fragments as well.
      }
    }
    await (rewritten ?? part).rename('${_library.directory.path}/$_folder/$name');
    await journal.forget(key);
    _library.setDownload(episode.id, DownloadState.downloading, path: '$_folder/$name');
  }

  /// The picture alone, in a file next to the sound's: that of as many lines
  /// as this device's screen shows, up to 1080, that the hardware decodes.
  Future<void> _youtubePicture(PodcastEpisode episode, transfer.Journal journal, CancellationToken token) async {
    final id = episode.pictureVideoId!;
    final session = await _youtube.session(token);
    _library.setDownload(episode.id, DownloadState.downloading);
    final key = _youtubeKey(episode.id, video: true);
    PictureFormat? format;
    for (var attempt = 0; ; attempt++) {
      final (playback, reason) = await session.playback(id, token, fresh: attempt > 0, fallback: attempt >= 2);
      if (playback == null) throw reason != null ? VideoUnavailable(reason) : StateError('YouTube won’t give this video');
      final chosen = format = switch (format) {
        null => _pictureFor(playback.pictures),
        final f => YouTube.samePicture(playback, f) ?? _pictureFor(playback.pictures),
      };
      if (chosen == null) throw StateError('YouTube has no picture of this video that plays here');
      try {
        final part = await transfer.download(
          _http,
          journal,
          key,
          await session.picture(playback, chosen, token),
          _share(episode.id, _soundShare, 1),
          token,
        );
        final name = '${episode.id}$_videoMark${chosen.codec == PictureCodec.vp9 ? '.webm' : '.mp4'}';
        await part.rename('${_library.directory.path}/$_folder/$name');
        await journal.forget(key);
        _library.setDownload(episode.id, DownloadState.downloading, videoPath: '$_folder/$name');
        return;
      } on MediaUnavailable {
        if (attempt == 2) rethrow;
      }
    }
  }

  PictureFormat? _pictureFor(List<PictureFormat> pictures) {
    final display = PlatformDispatcher.instance.displays.firstOrNull?.size.shortestSide ?? 1080;
    final usual = pictures.where((p) => min(p.width, p.height) <= 1080 && playsCodec(p.codec)).toList();
    final h264 = usual.where((p) => p.codec == PictureCodec.h264).toList();
    // Sharpest first: the last that's enough.
    final usable = h264.isNotEmpty ? h264 : usual;
    return usable.where((p) => min(p.width, p.height) >= display).lastOrNull ?? usable.firstOrNull;
  }

  /// Reports a part of [episode]'s download, if it has two, as that much of
  /// the whole.
  transfer.Progress _share(int episode, double from, double to) => (done, total) {
    final part = total == 0 ? 0.0 : done / total;
    _progress(episode, _library.episode(episode)?.downloadVideo ?? false ? from + (to - from) * part : part);
  };

  /// Asks again, in a while, for the downloads of live streams YouTube was
  /// still processing.
  void _waitForYouTube() {
    _processingTimer ??= Timer(_processingEvery, () {
      _processingTimer = null;
      for (final e in _library.unfinishedDownloads()) {
        if (e.downloadState == DownloadState.queued && e.downloadError == processingNote && !_youtubeRunning.containsKey(e.id)) {
          unawaited(_resume(e));
        }
      }
    });
  }

  Future<void> close() async {
    _tidyTimer?.cancel();
    _processingTimer?.cancel();
    _life.cancel();
    await _updates?.cancel();
    _journal?.close();
    _http.close(force: true);
  }
}

/// A pass of [tidyDownloads] running, and whether another was asked for
/// meanwhile.
Future<void>? _tidying;
var _tidyAgain = false;

/// Applies the listener's storage rules (Settings, Storage) to finished
/// downloads, in order: played episodes past [PlayerSettings.removePlayedAfter],
/// downloads unused for [PlayerSettings.removeUnplayedAfter], then the
/// longest unused until the rest fit [PlayerSettings.storageLimit]. The
/// episode playing and Up Next stay, and running downloads aren't touched.
/// Calls while a pass runs fold into one more pass after it.
Future<void> tidyDownloads(Library library, Downloads downloads) async {
  if (_tidying case final running?) {
    _tidyAgain = true;
    return running;
  }
  final pass = () async {
    do {
      _tidyAgain = false;
      try {
        await _tidy(library, downloads);
      } catch (e, stack) {
        _storageLog.warning('Tidying downloads failed', e, stack);
      }
    } while (_tidyAgain);
  }();
  _tidying = pass;
  try {
    await pass;
  } finally {
    _tidying = null;
  }
}

Future<void> _tidy(Library library, Downloads downloads) async {
  // Deleting what's on an SD card that's out would only forget it.
  if (library.cardAway) return;
  final settings = library.settings;
  final now = DateTime.now();
  // The same video may be playing or queued in another show.
  final playing = switch (library.nowPlaying) {
    final id? => library.episode(id)?.downloadId,
    null => null,
  };
  final queued = {for (final e in library.queue) e.downloadId};
  final stored = library.storedDownloads();
  // The episode playing stays until it's played through; Up Next holds only
  // unplayed ones.
  bool kept(StoredDownload d) => queued.contains(d.episode.id) || (d.episode.id == playing && !d.episode.played);
  final gone = <int>{};
  Future<void> remove(StoredDownload d, String why) async {
    _storageLog.info('Deleting “${d.episode.title}” (${d.episode.from}): $why');
    gone.add(d.episode.id);
    await downloads.delete(d.episode);
  }

  for (final d in stored) {
    if (kept(d)) continue;
    final played = settings.removePlayedAfter;
    final unused = settings.removeUnplayedAfter;
    if (played != null && d.episode.played && !(d.playedAt ?? d.lastUsed).isAfter(now.subtract(played))) {
      await remove(d, played == Duration.zero ? 'played' : 'played over ${_period(played)} ago');
    } else if (unused != null && !d.lastUsed.isAfter(now.subtract(unused))) {
      await remove(d, 'unplayed for ${_period(unused)}');
    }
  }

  final limit = settings.storageLimit;
  if (limit == null) return;
  final left = [for (final d in stored) if (!gone.contains(d.episode.id)) d];
  final sizes = [for (final d in left) library.downloadBytes(d.episode)];
  var total = sizes.fold(0, (a, b) => a + b);
  for (final (i, d) in left.indexed) {
    if (total <= limit) break;
    if (kept(d)) continue;
    await remove(d, 'downloads were over the ${_gigabytes(limit)} limit');
    total -= sizes[i];
  }
  if (total > limit) _storageLog.info('Downloads still over the ${_gigabytes(limit)} limit: the rest are playing or in Up Next');
}

String _period(Duration d) => switch (d.inDays) {
  0 => '${d.inHours} hours',
  1 => 'a day',
  final days when days % 30 == 0 => '${days ~/ 30} ${days == 30 ? 'month' : 'months'}',
  final days when days % 7 == 0 => '${days ~/ 7} ${days == 7 ? 'week' : 'weeks'}',
  final days => '$days days',
};

String _gigabytes(int bytes) => '${(bytes / 1e9).toStringAsFixed(bytes % 1000000000 == 0 ? 0 : 1)} GB';
