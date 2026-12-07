// The listener's podcast library on this device: the shows they follow,
// every episode their feeds list, where they stopped in each, what is
// downloaded, the Up Next queue and the player's settings. One SQLite file
// (library.sqlite) in the app's support directory; no account needed, and
// only a Cloud plan's sync (backend_sync.dart) sends any of it anywhere.
// Queries are synchronous (package:sqlite3 over FFI) and small, so widgets
// read straight from it on build; every change notifies once. No widgets
// here.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'db.dart';

import 'backend/api.dart' show SourceKind;
import 'chapters.dart';
import 'directory.dart' show AppleEpisodeArt;
import 'links.dart';
import 'migrations.dart';

import 'rss.dart';
import 'video.dart' show showsPictures;
import 'youtube.dart' show LiveState, RoughDate;

/// What a show in the library is.
enum PodcastKind {
  /// A podcast's RSS feed, a Listenjar feed among them.
  rss,

  /// A single YouTube video kept as a show of one episode, on this device
  /// only.
  youtube,

  /// A YouTube playlist or channel: its videos stream from YouTube, or from
  /// Listenjar where it stores them, and refreshing lists the new ones. In
  /// the listener's Cloud too, it stays this show (cloud_shows.dart).
  youtubeFeed,

  /// A podcast of the listener's own: YouTube videos they gathered, which
  /// stream from YouTube, or from Listenjar where it stores them. Signed in
  /// on a plan, it is their Listenjar feed ([Podcast.cloudFeedId]) on every
  /// device, in their Cloud or not.
  own,
}

/// A video a YouTube playlist or channel lists, as the library keeps it.
typedef YouTubeVideo = ({String id, String title, int? seconds, String? channelId, String? channel, LiveState? live, RoughDate? published});

/// A show the listener follows.
final class Podcast {
  const Podcast({
    required this.id,
    required this.feedUrl,
    required this.kind,
    required this.title,
    required this.author,
    required this.description,
    required this.artworkUrl,
    required this.link,
    required this.subscribedAt,
    required this.refreshedAt,
    required this.changedAt,
    required this.refreshError,
    required this.cloudFeedId,
    required this.autoDownload,
    required this.followed,
    required this.unplayed,
    required this.latestAt,
    required this.serial,
    required this.appleId,
    required this.appleCheckedAt,
    required this.watch,
    required this.channelId,
    required this.tabs,
  });

  final int id;
  final String feedUrl;
  final PodcastKind kind;
  final String title;
  final String author;
  final String description;
  final String? artworkUrl;
  final String? link;
  final DateTime subscribedAt;

  /// When a refresh last looked, whether or not anything changed.
  final DateTime? refreshedAt;

  /// When a refresh last found its episodes changed.
  final DateTime? changedAt;

  /// Why the last refresh failed, until one succeeds.
  final String? refreshError;

  /// The Listenjar feed a podcast of the listener's own is, once it has one.
  final String? cloudFeedId;
  final bool autoDownload;

  /// False for a show looked at from search, or a YouTube video played from
  /// it, that the listener hasn't followed: kept while something of it is
  /// playing, queued or downloaded.
  final bool followed;
  final int unplayed;
  final DateTime? latestAt;

  /// Its episodes go in order of their numbers, not their dates: a YouTube
  /// playlist's, in the playlist's order.
  final bool serial;

  /// The show's id in Apple's podcast directory, whose copies of its
  /// episodes' artwork the rows show ([PodcastEpisode.appleArtworkUrl]):
  /// null until looked for, 0 when Apple lists no show at its feed.
  final int? appleId;

  /// When Apple was last asked about the show.
  final DateTime? appleCheckedAt;

  /// Its tab in Now Playing, as the listener last left it: video, or audio.
  final bool watch;

  /// The channel whose YouTube playlist it is, once YouTube said; null for an
  /// album, which is nobody's.
  final String? channelId;

  /// The tabs of a YouTube channel's page, once YouTube said.
  final Set<ChannelTab>? tabs;

  /// The YouTube video, playlist or channel it is; null for any other.
  YouTubeLink? get source => switch (kind) {
    PodcastKind.youtube || PodcastKind.youtubeFeed => parseYouTubeLink(feedUrl),
    _ => null,
  };

  bool get isChannel => source?.kind == SourceKind.channel;

  /// The channel and the tab of its page that it lists, one YouTube keeps as
  /// a playlist: only looked at, and shown on that page.
  (String, ChannelTab)? get tabOf => followed || kind != PodcastKind.youtubeFeed ? null : tabOfList(source?.id ?? '');

  /// A single YouTube video kept as a show of its own.
  bool get isYouTube => kind == PodcastKind.youtube;

  /// Straight from YouTube, not a podcast feed: a video or a followed
  /// playlist or channel.
  bool get fromYouTube => kind != PodcastKind.rss;

  /// A podcast of the listener's own.
  bool get isOwn => kind == PodcastKind.own;

  /// Gets new episodes by refreshing: a feed, a playlist or a channel.
  bool get refreshes => kind == PodcastKind.rss || kind == PodcastKind.youtubeFeed;
}

enum DownloadState { none, queued, downloading, done, failed }

/// An episode of a show in the library, with the listener's place in it.
final class PodcastEpisode {
  const PodcastEpisode({
    required this.id,
    required this.podcastId,
    required this.guid,
    required this.title,
    required this.publishedAt,
    required this.publishedWithin,
    required this.duration,
    required this.audioUrl,
    required this.audioType,
    required this.audioBytes,
    required this.artworkUrl,
    required this.appleArtworkUrl,
    required this.link,
    required this.youtubeId,
    required this.season,
    required this.number,
    required this.position,
    required this.played,
    required this.downloadPath,
    required this.downloadState,
    required this.downloadProgress,
    required this.downloadError,
    required this.podcastTitle,
    required this.podcastAuthor,
    required this.podcastArtworkUrl,
    required this.alternates,
    required this.videoPath,
    required this.downloadVideo,
    required this.downloadId,
    required this.hosted,
    required this.sourceUrl,
    required this.channelId,
    required this.channel,
    required this.live,
    required this.startsAt,
  });

  final int id;
  final int podcastId;
  final String guid;
  final String title;
  final DateTime? publishedAt;

  /// How far off [publishedAt] may be, either way: a YouTube listing says
  /// only `4d ago` or `2y ago`. Null when it is the date itself.
  final Duration? publishedWithin;
  final Duration? duration;

  /// Null for a YouTube video, whose stream is looked up when it plays.
  final String? audioUrl;
  final String? audioType;
  final int? audioBytes;
  final String? artworkUrl;

  /// Apple's copy of the episode's artwork, which loads where the feed's
  /// image host may not, at 600 px rather than the feed's original.
  final String? appleArtworkUrl;
  final String? link;
  final String? youtubeId;
  final int? season;
  final int? number;

  /// Where the listener stopped; zero when they haven't started or finished.
  final Duration position;
  final bool played;
  final String? downloadPath;
  final DownloadState downloadState;
  final double downloadProgress;
  final String? downloadError;
  final String podcastTitle;
  final String podcastAuthor;
  final String? podcastArtworkUrl;

  /// What else its feed has it as, in other formats.
  final List<Enclosure> alternates;

  /// Its picture's file on this device: [downloadPath]'s own when one file
  /// has both.
  final String? videoPath;

  /// Its download is to have the picture.
  final bool downloadVideo;

  /// The episode whose download this is: itself, or the same YouTube video in
  /// another show. One download for all of them.
  final int downloadId;

  /// In a podcast of the listener's own that is their Listenjar feed.
  final bool hosted;

  /// What it was made from, in a show made of sources
  /// ([canonicalSourceUrl]): a YouTube video. The same in another show has
  /// the same place in it, played or not, and the same download.
  final String? sourceUrl;

  /// The YouTube channel it's from, where YouTube said.
  final String? channelId;
  final String? channel;

  /// It can't play yet.
  final LiveState? live;

  /// When a stream still to come is to start, once its page said.
  final DateTime? startsAt;

  /// Whether [other] is this episode, here or in another show.
  bool same(PodcastEpisode? other) => other != null && (other.id == id || sourceUrl != null && other.sourceUrl == sourceUrl);

  /// Where the episode comes from, as a line under its title: its show, or
  /// for a YouTube video that is a show of its own, the channel.
  String get from => podcastTitle == title && podcastAuthor.isNotEmpty ? podcastAuthor : podcastTitle;

  /// Its sound is on this device. A picture may still be downloading to it.
  bool get downloaded => downloadPath != null;

  /// Its feed's main file, whichever kind it is.
  Enclosure? get enclosure => switch (audioUrl) {
    final url? => Enclosure(url: url, type: audioType, bytes: audioBytes),
    null => null,
  };

  /// What its feed has to listen to: its main file, unless that's a video
  /// and there is one without the picture.
  Enclosure? get audio {
    final main = enclosure;
    if (main == null || !main.isVideo) return main;
    return alternates.where((a) => !a.isVideo).firstOrNull ?? main;
  }

  /// What its feed has to watch.
  List<Enclosure> get videos => [
    if (enclosure case final main? when main.isVideo) main,
    ...alternates.where((a) => a.isVideo),
  ];

  /// The YouTube video that has the episode's picture, in step with its
  /// sound. Another podcast's episode may link to a video of it too, cut
  /// differently: not that.
  String? get pictureVideoId => youtubeId ?? (hosted ? videoId : null);

  bool get hasVideo => showsPictures && (pictureVideoId != null || videoPath != null || videos.isNotEmpty);

  /// What of its feed downloads as its sound: a file, so not a stream in
  /// parts (HLS), and without the picture where there's one.
  Enclosure? get soundFile {
    final files = [?enclosure, ...alternates].where((f) => !f.isHls).toList();
    return files.where((f) => !f.isVideo).firstOrNull ?? files.firstOrNull;
  }

  /// What of its feed downloads as its picture, which has the sound too: the
  /// sharpest of 1080 lines or less.
  Enclosure? get pictureFile {
    final files = videos.where((v) => !v.isHls).toList();
    final usual = files.where((v) => (v.height ?? 0) <= 1080).toList();
    return (usual.isEmpty ? files : usual).fold(null, (best, v) => (v.height ?? 0) > (best?.height ?? -1) ? v : best);
  }

  /// Whether its picture can download.
  bool get videoDownloads => showsPictures && (pictureVideoId != null || pictureFile != null);
  bool get started => position > Duration.zero && !played;

  /// The YouTube video the episode is: a video added on its own, or a feed
  /// episode whose link is one (a podcast of the listener's own).
  String? get videoId => youtubeId ?? switch (link) {
    final link? => switch (parseYouTubeLink(link)) {
      YouTubeLink(kind: SourceKind.video, :final id) => id,
      _ => null,
    },
    null => null,
  };

  /// Small square art: a video's thumbnail, as the episode rows show it,
  /// else Apple's copy of the episode's picture, else the feed's, else the
  /// show's.
  String? get artwork => switch (videoId) {
    final id? => videoThumbnail(id),
    null => appleArtworkUrl ?? artworkUrl ?? podcastArtworkUrl,
  };

  /// Whether the cover is a video's 16:9 frame.
  bool get widescreen => videoId != null;

  /// The big cover: a video's sharpest frame, else [artwork].
  String? get cover => switch (videoId) {
    final id? => 'https://i.ytimg.com/vi/$id/maxresdefault.jpg',
    // Apple's image servers draw any size up to the original: the name's
    // last part says which.
    null => appleArtworkUrl?.replaceFirstMapped(RegExp(r'/\d+x\d+bb\.(\w+)$'), (m) => '/1200x1200bb.${m[1]}') ?? artwork,
  };

  /// What [cover] falls back to when a video has no 1280×720 frame:
  /// hqdefault, there for every video, whose 4:3 letterbox bars the 16:9
  /// frame crops away.
  String? get coverFallback => switch (videoId) {
    final id? => 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
    null => null,
  };

  /// What's left to hear, when the length is known.
  Duration? get remaining => switch (duration) {
    final d? when started => d - position,
    final d => d,
  };
}

/// The player's settings, kept with the library.
final class PlayerSettings {
  const PlayerSettings({
    this.speed = 1.0,
    this.skipBack = const Duration(seconds: 15),
    this.skipForward = const Duration(seconds: 30),
    this.remoteSkips = true,
    this.autoDownload = false,
    this.wifiOnly = true,
    this.removePlayedAfter = Duration.zero,
    this.removeUnplayedAfter,
    this.storageLimit,
    this.downloadVideo = false,
  });

  /// Playback speed, 0.5 to 3.
  final double speed;
  final Duration skipBack;
  final Duration skipForward;

  /// Headphone and keyboard next/previous skip within the episode, like
  /// most podcast players, instead of changing episodes.
  final bool remoteSkips;

  /// New episodes of every show download as they arrive.
  final bool autoDownload;

  /// Automatic downloads wait for Wi-Fi (Android and iOS).
  final bool wifiOnly;

  /// How long a played episode's download stays: zero deletes it once the
  /// episode ends, null keeps it.
  final Duration? removePlayedAfter;

  /// Downloads not played, or since downloaded, for this long are deleted;
  /// null keeps them.
  final Duration? removeUnplayedAfter;

  /// Bytes downloads may take before the least recently used go; null for
  /// no limit.
  final int? storageLimit;

  /// Downloads come with the picture, where there is one.
  final bool downloadVideo;

  PlayerSettings copyWith({
    double? speed,
    Duration? skipBack,
    Duration? skipForward,
    bool? remoteSkips,
    bool? autoDownload,
    bool? wifiOnly,
    Object? removePlayedAfter = _same,
    Object? removeUnplayedAfter = _same,
    Object? storageLimit = _same,
    bool? downloadVideo,
  }) => PlayerSettings(
    speed: speed ?? this.speed,
    skipBack: skipBack ?? this.skipBack,
    skipForward: skipForward ?? this.skipForward,
    remoteSkips: remoteSkips ?? this.remoteSkips,
    autoDownload: autoDownload ?? this.autoDownload,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    removePlayedAfter: identical(removePlayedAfter, _same) ? this.removePlayedAfter : removePlayedAfter as Duration?,
    removeUnplayedAfter: identical(removeUnplayedAfter, _same) ? this.removeUnplayedAfter : removeUnplayedAfter as Duration?,
    storageLimit: identical(storageLimit, _same) ? this.storageLimit : storageLimit as int?,
    downloadVideo: downloadVideo ?? this.downloadVideo,
  );
}

/// What [PlayerSettings.copyWith] takes for a nullable setting left as is.
const _same = Object();

/// A finished download, with when it was last used: played, or else
/// downloaded.
typedef StoredDownload = ({PodcastEpisode episode, DateTime? playedAt, DateTime lastUsed});

/// How a show's episodes are listed.
enum EpisodeFilter { all, unplayed, downloaded }

/// How Library draws the shows (library_page.dart): a wall of covers, or a
/// list of rows.
enum ShowsView { covers, list }

/// The order of the shows the listener follows, in Library and the
/// sidebar: newest episode first, by name, or most recently followed first.
enum LibraryOrder { latest, name, followed }


final class Library extends ChangeNotifier {
  Library._(this._db, this.directory) {
    _load();
  }

  final Database _db;

  /// The app's support directory; downloads live in `episodes/` under it.
  final Directory directory;

  static Future<Library> open() async {
    final support = await getApplicationSupportDirectory();
    await support.create(recursive: true);
    final db = openDatabase('${support.path}/library.sqlite')
      ..execute('pragma journal_mode = wal')
      ..execute('pragma foreign_keys = on');
    await migrate(db, 'library', support);
    return Library._(db, support);
  }

  /// The source of an episode with [youtubeId] or [link], in a show made of
  /// sources: its canonical URL ([canonicalSourceUrl]).
  static String? _sourceOf({String? youtubeId, String? link}) => switch ((youtubeId, link)) {
    (final id?, _) => _watchUrl(id),
    (null, final link?) => canonicalSourceUrl(link),
    _ => null,
  };

  /// Keys [podcast]'s episodes by source, a show made of sources from now
  /// on: of several made from one source, one stays, the copy its Listenjar
  /// feed has, else the one listened to, with where the listener was, Up
  /// Next and Now Playing moved to it. Returns the download paths of those
  /// that went, to delete. Run inside a transaction.
  static List<String> _keySources(Database db, int podcast) {
    final rows = db.select('''
      select e.id, e.youtube_id, e.link, e.audio_url, e.download_state, e.download_path, e.video_path, e.played, e.position_ms,
        e.played_at, e.id in (select episode_id from queue) as queued,
        e.id in (select episode_id from now_playing where episode_id is not null) as playing
      from episodes e where e.podcast_id = ?
    ''', [podcast]);
    final bySource = <String, List<Row>>{};
    for (final r in rows) {
      if (_sourceOf(youtubeId: r['youtube_id'] as String?, link: r['link'] as String?) case final source?) {
        (bySource[source] ??= []).add(r);
      }
    }
    final dropped = <String>[];
    int rank(Row r) =>
      (r['audio_url'] != null ? 16 : 0) + (r['download_state'] == 'done' ? 8 : 0) + (r['playing'] == 1 ? 4 : 0) +
      (r['queued'] == 1 ? 2 : 0) + (r['position_ms'] as int > 0 || r['played'] == 1 ? 1 : 0);
    for (final MapEntry(key: source, value: same) in bySource.entries) {
      same.sort((a, b) => switch (rank(b).compareTo(rank(a))) {
        0 => (a['id'] as int).compareTo(b['id'] as int),
        final c => c,
      });
      final keep = same.first['id'] as int;
      final others = same.skip(1).toList();
      if (others.isNotEmpty) {
        final last = [...same]..sort((a, b) => ((b['played_at'] as int?) ?? 0).compareTo((a['played_at'] as int?) ?? 0));
        final played = same.any((r) => r['played'] == 1);
        db.execute(
          'update episodes set played = ?, position_ms = ?, played_at = ? where id = ?',
          [played ? 1 : 0, played ? 0 : last.first['position_ms'], last.first['played_at'], keep],
        );
        for (final r in others) {
          final id = r['id'] as int;
          if (r['queued'] == 1) db.execute('update or ignore queue set episode_id = ? where episode_id = ?', [keep, id]);
          if (r['playing'] == 1) db.execute('update now_playing set episode_id = ? where id = 1', [keep]);
          for (final column in const ['download_path', 'video_path']) {
            if (r[column] case final String path when path != same.first[column]) dropped.add(path);
          }
          db.execute('delete from episodes where id = ?', [id]);
        }
      }
      db.execute('update episodes set source_url = ? where id = ?', [source, keep]);
    }
    return dropped;
  }

  List<Podcast> _podcasts = const [];
  List<Podcast> _followed = const [];
  late PlayerSettings _settings;
  double? _sidebarWidth;
  late bool _searchesYouTube;
  late bool _searchesEpisodes;
  late ShowsView _showsView;
  late LibraryOrder _showOrder;

  /// The shows the listener follows, in [showOrder].
  List<Podcast> get podcasts => _followed;
  PlayerSettings get settings => _settings;

  void _load() {
    _podcasts = _db.select('''
      select p.*,
        (select count(*) from episodes e where e.podcast_id = p.id and e.played = 0 and e.live is null) as unplayed,
        (select max(published_at) from episodes e where e.podcast_id = p.id) as latest_at
      from podcasts p
      order by coalesce(latest_at, p.subscribed_at) desc
    ''').map(_podcast).toList();
    final kv = {for (final row in _db.select('select key, value from settings')) row['key'] as String: row['value'] as String};
    _showsView = ShowsView.values.asNameMap()[kv['shows_view']] ?? ShowsView.covers;
    _showOrder = LibraryOrder.values.asNameMap()[kv['show_order']] ?? LibraryOrder.latest;
    _followed = _ordered(_podcasts.where((p) => p.followed));
    _sidebarWidth = double.tryParse(kv['sidebar_width'] ?? '');
    _searchesYouTube = kv['searches_youtube'] == 'true';
    _searchesEpisodes = kv['searches_episodes'] == 'true';
    const d = PlayerSettings();
    _settings = PlayerSettings(
      speed: double.tryParse(kv['speed'] ?? '') ?? d.speed,
      skipBack: Duration(seconds: int.tryParse(kv['skip_back'] ?? '') ?? d.skipBack.inSeconds),
      skipForward: Duration(seconds: int.tryParse(kv['skip_forward'] ?? '') ?? d.skipForward.inSeconds),
      remoteSkips: (kv['remote_skips'] ?? '${d.remoteSkips}') == 'true',
      autoDownload: (kv['auto_download'] ?? '${d.autoDownload}') == 'true',
      wifiOnly: (kv['wifi_only'] ?? '${d.wifiOnly}') == 'true',
      // Before remove_played_after, a switch: delete played downloads or not.
      removePlayedAfter: switch (kv['remove_played_after']) {
        final v? => _seconds(v),
        null => kv['delete_played'] == 'false' ? null : d.removePlayedAfter,
      },
      removeUnplayedAfter: switch (kv['remove_unplayed_after']) {
        final v? => _seconds(v),
        null => d.removeUnplayedAfter,
      },
      storageLimit: switch (int.tryParse(kv['storage_limit_bytes'] ?? '')) {
        final b? when b > 0 => b,
        _ => d.storageLimit,
      },
      downloadVideo: (kv['download_video'] ?? '${d.downloadVideo}') == 'true',
    );
  }

  void _changed() {
    _load();
    notifyListeners();
  }

  /// The library's database, for keeping it in step with Listenjar Cloud
  /// (backend_sync.dart), which calls [reload] after changing it.
  Database get database => _db;
  void reload() => _changed();

  static Podcast _podcast(Row r) => Podcast(
    id: r['id'] as int,
    feedUrl: r['feed_url'] as String,
    kind: PodcastKind.values.byName(r['kind'] as String),
    title: r['title'] as String,
    author: r['author'] as String,
    description: r['description'] as String,
    artworkUrl: r['artwork_url'] as String?,
    link: r['link'] as String?,
    subscribedAt: DateTime.fromMillisecondsSinceEpoch(r['subscribed_at'] as int),
    refreshedAt: _time(r['refreshed_at']),
    changedAt: _time(r['changed_at']),
    refreshError: r['refresh_error'] as String?,
    cloudFeedId: r['cloud_feed_id'] as String?,
    autoDownload: r['auto_download'] == 1,
    followed: r['followed'] == 1,
    unplayed: r['unplayed'] as int? ?? 0,
    latestAt: _time(r['latest_at']),
    serial: r['serial'] == 1,
    appleId: r['apple_id'] as int?,
    appleCheckedAt: _time(r['apple_checked_at']),
    watch: r['watch'] != 0,
    channelId: r['channel_id'] as String?,
    tabs: switch (r['tabs']) {
      final String tabs => {for (final name in tabs.split(' ')) ...ChannelTab.values.where((t) => t.name == name)},
      _ => null,
    },
  );

  /// A stored duration: whole seconds, negative for none.
  static Duration? _seconds(String value) => switch (int.tryParse(value)) {
    final s? when s >= 0 => Duration(seconds: s),
    _ => null,
  };

  static DateTime? _time(Object? ms) => ms is int ? DateTime.fromMillisecondsSinceEpoch(ms) : null;

  static const _episodeColumns = '''
    e.id, e.podcast_id, e.guid, e.title, e.published_at, e.published_within, e.duration_ms, e.audio_url, e.audio_type,
    e.audio_bytes, e.artwork_url, e.apple_artwork_url, e.link, e.youtube_id, e.season, e.number, e.position_ms, e.played,
    d.id as download_id, d.download_path, d.download_state, d.download_progress, d.download_error,
    e.alternates, d.video_path, d.download_video,
    e.source_url, e.channel_id, e.channel, e.live, e.starts_at,
    p.title as podcast_title, p.author as podcast_author, p.artwork_url as podcast_artwork_url,
    p.cloud_feed_id is not null as hosted
  ''';

  /// The shows of the episodes `e`, and the episodes `d` whose downloads
  /// theirs are: their own, else the same video's in another show.
  static const _joined = '''
    join podcasts p on p.id = e.podcast_id
    join episodes d on d.id = case when e.source_url is null or e.download_state != 'none' then e.id else coalesce(
      (select s.id from episodes s where s.source_url = e.source_url and s.download_state != 'none' order by s.id limit 1), e.id
    ) end
  ''';

  static PodcastEpisode _episode(Row r) => PodcastEpisode(
    id: r['id'] as int,
    podcastId: r['podcast_id'] as int,
    guid: r['guid'] as String,
    title: r['title'] as String,
    publishedAt: _time(r['published_at']),
    publishedWithin: switch (r['published_within']) {
      final int ms => Duration(milliseconds: ms),
      _ => null,
    },
    duration: switch (r['duration_ms']) {
      final int ms when ms > 0 => Duration(milliseconds: ms),
      _ => null,
    },
    audioUrl: r['audio_url'] as String?,
    audioType: r['audio_type'] as String?,
    audioBytes: r['audio_bytes'] as int?,
    artworkUrl: r['artwork_url'] as String?,
    appleArtworkUrl: r['apple_artwork_url'] as String?,
    link: r['link'] as String?,
    youtubeId: r['youtube_id'] as String?,
    season: r['season'] as int?,
    number: r['number'] as int?,
    position: Duration(milliseconds: r['position_ms'] as int),
    played: r['played'] == 1,
    downloadPath: r['download_path'] as String?,
    downloadState: DownloadState.values.byName(r['download_state'] as String),
    downloadProgress: (r['download_progress'] as num).toDouble(),
    downloadError: r['download_error'] as String?,
    podcastTitle: r['podcast_title'] as String,
    podcastAuthor: r['podcast_author'] as String? ?? '',
    podcastArtworkUrl: r['podcast_artwork_url'] as String?,
    alternates: switch (r['alternates']) {
      final String json => [for (final e in jsonDecode(json) as List) Enclosure.fromJson(e as Map<String, Object?>)],
      _ => const [],
    },
    videoPath: r['video_path'] as String?,
    downloadVideo: r['download_video'] == 1,
    downloadId: r['download_id'] as int,
    hosted: r['hosted'] == 1,
    sourceUrl: r['source_url'] as String?,
    channelId: r['channel_id'] as String?,
    channel: r['channel'] as String?,
    live: switch (r['live']) {
      final String name => LiveState.values.asNameMap()[name],
      _ => null,
    },
    startsAt: _time(r['starts_at']),
  );

  List<PodcastEpisode> _episodes(String where, [List<Object?> args = const [], String order = 'e.published_at desc, e.id desc', int? limit]) =>
    _db.select(
      'select $_episodeColumns from episodes e $_joined where $where order by $order${limit == null ? '' : ' limit $limit'}',
      args,
    ).map(_episode).toList();

  /// Any show in the library, followed or not.
  Podcast? podcast(int id) => _podcasts.where((p) => p.id == id).firstOrNull;

  /// The show at [feedUrl], however it's spelled: `http` or `https`, the
  /// host's case, a trailing slash, YouTube's other links to the same
  /// playlist or channel ([canonicalSourceUrl]). One show per feed.
  Podcast? podcastByUrl(String feedUrl) {
    final url = canonicalSourceUrl(feedUrl);
    return _podcasts.where((p) => p.feedUrl == feedUrl).firstOrNull
      ?? _podcasts.where((p) => canonicalSourceUrl(p.feedUrl) == url).firstOrNull;
  }

  /// The show of the YouTube playlist or channel at [url]. One show per
  /// source.
  Podcast? podcastBySource(String url) => podcastByUrl(canonicalSourceUrl(url));

  /// Follows a show the listener was only looking at.
  void follow(int podcast) {
    _db.execute(
      'update podcasts set followed = 1, subscribed_at = ? where id = ? and followed = 0',
      [DateTime.now().millisecondsSinceEpoch, podcast],
    );
    _changed();
  }

  /// Forgets shows looked at but never followed, a day after they were, once
  /// nothing of theirs is playing, queued or downloaded, or was played in the
  /// last day. Where the listener was in them goes too: that's kept for what
  /// is in the library.
  void forgetUnfollowed() {
    final dayAgo = DateTime.now().subtract(const Duration(days: 1)).millisecondsSinceEpoch;
    _db.execute('''
      delete from podcasts where followed is 0 and subscribed_at < ? and not exists (
        select 1 from episodes e where e.podcast_id is podcasts.id and (
          e.download_state is not 'none' or e.played_at >= ?
          or e.id in (select episode_id from queue)
          or e.id in (select episode_id from now_playing where episode_id is not null)
        )
      )
    ''', [dayAgo, dayAgo]);
    _changed();
  }

  /// [podcast]'s episodes, newest first unless [oldestFirst], or a serial
  /// show's last first unless [oldestFirst]; with a [query],
  /// only those whose title or show notes hold every one of its words. What
  /// a followed playlist or channel streams live isn't an episode until it
  /// has ended.
  List<PodcastEpisode> episodes(int podcast, {EpisodeFilter filter = EpisodeFilter.all, bool oldestFirst = false, String query = ''}) {
    final words = query.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    final where = [
      switch (filter) {
        EpisodeFilter.all => 'e.podcast_id = ?',
        EpisodeFilter.unplayed => 'e.podcast_id = ? and e.played = 0',
        EpisodeFilter.downloaded => "e.podcast_id = ? and d.download_state != 'none'",
      },
      "(e.live is null or p.followed is 0 or p.kind in ('youtube', 'own'))",
      for (final _ in words) r"(e.title like ? escape '\' or e.description like ? escape '\')",
    ].join(' and ');
    final args = <Object?>[
      podcast,
      for (final w in words) ...List.filled(2, '%${w.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%'),
    ];
    // A serial show's by number, those without one last.
    const number = 'case when p.serial = 1 then coalesce(e.number, 9223372036854775807) end';
    // A playlist's or channel's videos by their place in its listing, after
    // the dated ones a refresh found: one gets its date as it plays, and
    // doesn't move for it. Hosted by Listenjar their dates come first.
    const listed = "case when p.kind = 'youtubeFeed' then e.place is not null end";
    const place = "case when p.kind = 'youtubeFeed' then e.place end";
    return _episodes(
      where,
      args,
      oldestFirst
        ? '$number asc, $listed desc, $place desc, e.published_at asc, e.place desc, e.id asc'
        : '$number desc, $listed asc, $place asc, e.published_at desc, e.place asc, e.id desc',
    );
  }

  PodcastEpisode? episode(int id) => _episodes('e.id = ?', [id]).firstOrNull;

  /// [podcast]'s episode with [guid], else the one whose audio is at
  /// [audioUrl].
  PodcastEpisode? episodeIn(int podcast, {String? guid, String? audioUrl}) {
    final byGuid = guid == null ? null : _episodes('e.podcast_id = ? and e.guid = ?', [podcast, guid]).firstOrNull;
    if (byGuid != null || audioUrl == null) return byGuid;
    return _episodes('e.podcast_id = ? and e.audio_url = ?', [podcast, audioUrl]).firstOrNull;
  }

  /// The YouTube video [videoId] as an episode of its own, once it was
  /// played or kept from search ([addYouTubeVideo]), else the one it is in a
  /// podcast of the listener's own ([addOwnVideo]).
  PodcastEpisode? youtubeVideo(String videoId) {
    final url = _watchUrl(videoId);
    if (_episodes('p.feed_url is ?', [url]).firstOrNull case final alone?) return alone;
    final own = [for (final p in _followed) if (p.isOwn) p.id];
    return _episodes(
      'e.podcast_id in (select value from json_each(?)) and e.source_url is not null and e.source_url is ?',
      [jsonEncode(own), url],
      'e.played_at desc, e.id desc',
      1,
    ).firstOrNull;
  }

  /// The show notes of [id], HTML or text.
  String description(int id) =>
    _db.select('select description from episodes where id = ?', [id]).firstOrNull?['description'] as String? ?? '';

  /// Unplayed episodes of the shows the listener follows, newest first:
  /// what's new.
  List<PodcastEpisode> latest({int limit = 100}) =>
    _episodes('e.played is 0 and p.followed is 1 and e.live is null', const [], 'e.published_at desc, e.id desc', limit);

  /// Episodes of the shows the listener follows that they stopped partway
  /// through, most recent first; a video in several, once. Not a video or a
  /// show they only looked at.
  List<PodcastEpisode> inProgress({int limit = 20}) {
    final seen = <String>{};
    return [
      for (final e in _episodes('e.played is 0 and e.position_ms > 0 and p.followed is 1', const [], 'e.played_at desc, e.id desc', limit * 2))
        if (e.sourceUrl == null || seen.add(e.sourceUrl!)) e,
    ].take(limit).toList();
  }

  /// Every download, finished or not, newest first.
  List<PodcastEpisode> downloads() => _episodes("e.download_state != 'none'", const [], 'e.added_at desc, e.id desc');

  /// The episodes in Up Next, in order.
  List<PodcastEpisode> get queue {
    return _db.select(
      'select $_episodeColumns from queue q join episodes e on e.id = q.episode_id $_joined order by q.position',
    ).map(_episode).toList();
  }

  /// The episodes that are [episode]: itself, and the same video in other
  /// shows.
  static const _same = '''
    select s.id from episodes s join episodes o on o.id = ? and (s.id = o.id or s.source_url = o.source_url)
  ''';

  /// The sources of [podcast]'s episodes.
  static const _sourcesOf = 'select source_url from episodes where podcast_id = ? and source_url is not null';

  /// Brings the episodes made from [sources], a query of source URLs, in
  /// step: where the listener is in one, and whether they played it, is the
  /// same in every show that has it, as they played it last. Run after
  /// anything that adds such episodes or moves the listener's place in them.
  static void _share(Database db, String sources, List<Object?> args) => db.execute('''
    update episodes set (position_ms, played, played_at) = (
      select s.position_ms, s.played, s.played_at from episodes s
      where s.source_url = episodes.source_url and s.played_at is not null
      order by s.played_at desc, s.id limit 1
    )
    where source_url in ($sources) and exists (
      select 1 from episodes s
      where s.source_url = episodes.source_url and s.played_at > coalesce(episodes.played_at, 0)
    )
  ''', args);

  /// [podcast]'s episodes took places from elsewhere: so do the same videos
  /// in other shows.
  void sharePlaces(int podcast) => _share(_db, _sourcesOf, [podcast]);

  bool queued(int episode) => _db.select('select 1 from queue where episode_id in ($_same)', [episode]).isNotEmpty;

  // Following.

  /// Stores the feed at [feedUrl] and its episodes, followed if [follow]
  /// (a show already followed stays followed). Returns the show.
  Podcast subscribe(String feedUrl, ParsedFeed feed, {String? etag, String? lastModified, String? cloudFeedId, bool follow = true}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('''
      insert into podcasts (feed_url, title, author, description, artwork_url, link, subscribed_at, refreshed_at, etag, last_modified, cloud_feed_id, followed, serial)
      values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      on conflict (feed_url) do update set
        title = excluded.title, author = excluded.author, description = excluded.description, serial = excluded.serial,
        artwork_url = excluded.artwork_url, link = excluded.link, refreshed_at = excluded.refreshed_at,
        etag = excluded.etag, last_modified = excluded.last_modified, refresh_error = null,
        cloud_feed_id = coalesce(excluded.cloud_feed_id, podcasts.cloud_feed_id),
        followed = max(podcasts.followed, excluded.followed),
        subscribed_at = case when podcasts.followed = 0 and excluded.followed = 1 then excluded.subscribed_at else podcasts.subscribed_at end
    ''', [feedUrl, feed.title, feed.author, feed.description, feed.artworkUrl, feed.link, now, now, etag, lastModified, cloudFeedId, follow ? 1 : 0, feed.serial ? 1 : 0]);
    final id = _db.select('select id from podcasts where feed_url = ?', [feedUrl]).first['id'] as int;
    final fresh = _db.select('select count(*) as n from episodes where podcast_id = ?', [id]).first['n'] == 0;
    _store(id, feed.episodes, playedBefore: fresh ? _newestCount : null);
    _changed();
    return podcast(id)!;
  }

  /// A new show's episodes beyond this many, counted from the newest, start
  /// played, so following a show with years of back catalogue doesn't fill
  /// what's new.
  static const _newestCount = 3;

  /// Stores [episodes] of [podcast] and updates the ones it has; returns the
  /// ids of the new ones. In a show Listenjar hosts, an episode still
  /// streaming from its source becomes the feed's once its upload is in
  /// it, matched by source URL ([canonicalSourceUrl]): the same row, so
  /// where the listener is, its download and its place in Up Next stay.
  List<int> _store(int podcast, List<ParsedEpisode> episodes, {int? playedBefore}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final sorted = [...episodes]..sort((a, b) => (b.publishedAt ?? DateTime(0)).compareTo(a.publishedAt ?? DateTime(0)));
    final known = {
      for (final row in _db.select('select guid from episodes where podcast_id = ?', [podcast])) row['guid'] as String,
    };
    // A Listenjar feed is made of sources, one episode each: the feed's
    // episode of a source here already, streaming or under a guid the feed
    // had for it before, is that row. Once the feed has its audio it plays
    // that, no longer the video ([PodcastEpisode.audioUrl]).
    final keyed = _db.select('select 1 from podcasts where id = ? and cloud_feed_id is not null', [podcast]).isNotEmpty;
    final bySource = <String, String>{
      if (keyed)
        for (final row in _db.select('select guid, source_url from episodes where podcast_id = ? and source_url is not null', [podcast]))
          row['source_url'] as String: row['guid'] as String,
    };
    // The Cloud knows nothing of it under its new guid.
    final handOver = _db.prepare('update episodes set guid = ?, cloud_played_at = null where podcast_id = ? and guid = ?');
    final added = <int>[];
    // Of two the feed lists from one source, the first stays.
    final insert = _db.prepare('''
      insert into episodes (podcast_id, guid, title, description, published_at, duration_ms, audio_url, audio_type,
        audio_bytes, artwork_url, link, season, number, played, added_at, source_url, alternates)
      values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      on conflict do nothing
      returning id
    ''');
    final update = _db.prepare('''
      update or ignore episodes set title = ?, description = ?, published_at = ?, published_within = null, duration_ms = coalesce(?, duration_ms),
        audio_url = ?, audio_type = ?, audio_bytes = ?, artwork_url = ?, link = ?, season = ?, number = ?,
        source_url = ?, alternates = ?, youtube_id = iif(? is null, youtube_id, null)
      where podcast_id = ? and guid = ?
    ''');
    _db.execute('begin');
    try {
      for (final (i, e) in sorted.indexed) {
        final source = keyed ? _sourceOf(link: e.link) : null;
        if (!known.contains(e.guid)) {
          if (bySource[source] case final was?) {
            handOver.execute([e.guid, podcast, was]);
            known
              ..remove(was)
              ..add(e.guid);
            bySource[source!] = e.guid;
          }
        }
        if (known.contains(e.guid)) {
          update.execute([
            e.title, e.description, e.publishedAt?.millisecondsSinceEpoch, e.duration?.inMilliseconds, e.audioUrl,
            e.audioType, e.audioBytes, e.artworkUrl, e.link, e.season, e.number, source, _alternates(e), e.audioUrl, podcast, e.guid,
          ]);
          continue;
        }
        final rows = insert.select([
          podcast, e.guid, e.title, e.description, e.publishedAt?.millisecondsSinceEpoch, e.duration?.inMilliseconds,
          e.audioUrl, e.audioType, e.audioBytes, e.artworkUrl, e.link, e.season, e.number,
          playedBefore != null && i >= playedBefore ? 1 : 0, now, source, _alternates(e),
        ]);
        if (rows.firstOrNull case final row?) {
          added.add(row['id'] as int);
          known.add(e.guid);
          if (source != null) bySource[source] = e.guid;
        }
      }
      if (keyed) _share(_db, _sourcesOf, [podcast]);
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    } finally {
      insert.close();
      update.close();
      handOver.close();
    }
    return added;
  }

  static String? _alternates(ParsedEpisode e) => e.alternates.isEmpty ? null : jsonEncode(e.alternates);

  /// Whether any of [podcast]'s latest 200 episodes, as many as Apple's
  /// directory lists, lacks Apple's copy of its artwork.
  bool missesAppleArtwork(int podcast) => _db.select('''
    select 1 from (select apple_artwork_url from episodes where podcast_id = ? order by published_at desc limit 200)
    where apple_artwork_url is null limit 1
  ''', [podcast]).isNotEmpty;

  /// What Apple's directory answered for [podcast]: its id there (0 for
  /// none) and its copies of the episodes' artwork, matched by guid, else by
  /// audio URL.
  void appleAnswered(int podcast, int appleId, List<AppleEpisodeArt> art) {
    final byGuid = _db.prepare('update episodes set apple_artwork_url = ? where podcast_id = ? and guid = ?');
    final byAudio = _db.prepare('update episodes set apple_artwork_url = ? where podcast_id = ? and audio_url = ?');
    _db.execute('begin');
    try {
      for (final a in art) {
        if (a.guid case final guid?) byGuid.execute([a.artworkUrl, podcast, guid]);
        if ((a.guid == null || _db.updatedRows == 0) && a.audioUrl != null) byAudio.execute([a.artworkUrl, podcast, a.audioUrl]);
      }
      _db.execute(
        'update podcasts set apple_id = ?, apple_checked_at = ? where id = ?',
        [appleId, DateTime.now().millisecondsSinceEpoch, podcast],
      );
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    } finally {
      byGuid.close();
      byAudio.close();
    }
    _changed();
  }

  /// What a refresh found: the feed, unless it hadn't changed. Returns the
  /// new episodes.
  List<PodcastEpisode> refreshed(int podcast, FeedFetch fetch) {
    final now = DateTime.now().millisecondsSinceEpoch;
    var added = const <int>[];
    if (fetch.feed case final feed?) {
      _db.execute('''
        update podcasts set title = ?, author = ?, description = ?, artwork_url = coalesce(?, artwork_url), link = ?, serial = ?
        where id = ?
      ''', [feed.title, feed.author, feed.description, feed.artworkUrl, feed.link, feed.serial ? 1 : 0, podcast]);
      added = _store(podcast, feed.episodes);
    }
    final moved = fetch.feed?.newFeedUrl ?? fetch.url.toString();
    _db.execute(
      'update podcasts set refreshed_at = ?, refresh_error = null, etag = ?, last_modified = ? where id = ?',
      [now, fetch.etag, fetch.lastModified, podcast],
    );
    if (added.isNotEmpty) _changedNow(podcast, now);
    if (moved != podcastFeedUrl(podcast) && podcastByUrl(moved) == null) {
      _db
        ..execute('update podcasts set feed_url = ? where id = ?', [moved, podcast])
        // Nor does the Cloud know its episodes there.
        ..execute('update episodes set cloud_played_at = null where podcast_id = ?', [podcast]);
    }
    _changed();
    return [for (final id in added) ?episode(id)];
  }

  void _changedNow(int podcast, int now) => _db.execute('update podcasts set changed_at = ? where id = ?', [now, podcast]);

  String? podcastFeedUrl(int podcast) =>
    _db.select('select feed_url from podcasts where id = ?', [podcast]).firstOrNull?['feed_url'] as String?;

  /// The validators of [podcast]'s last fetch.
  (String?, String?) validators(int podcast) {
    final row = _db.select('select etag, last_modified from podcasts where id = ?', [podcast]).firstOrNull;
    return (row?['etag'] as String?, row?['last_modified'] as String?);
  }

  void refreshFailed(int podcast, Object error) {
    _db.execute('update podcasts set refresh_error = ? where id = ?', ['$error', podcast]);
    _changed();
  }

  /// Keeps a YouTube video as a show of one episode, in the library if
  /// [follow].
  Podcast addYouTubeVideo({
    bool follow = true,
    required String videoId,
    required String title,
    required String channel,
    String? channelId,
    required String? artworkUrl,
    required Duration? duration,
    required String description,
    required DateTime? publishedAt,
    LiveState? live,
    DateTime? startsAt,
  }) {
    final url = _watchUrl(videoId);
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('''
      insert into podcasts (feed_url, kind, title, author, description, artwork_url, link, subscribed_at, refreshed_at, followed)
      values (?, 'youtube', ?, ?, ?, ?, ?, ?, ?, ?)
      on conflict (feed_url) do update set followed = max(podcasts.followed, excluded.followed)
    ''', [url, title, channel, description, artworkUrl, url, now, now, follow ? 1 : 0]);
    final id = _db.select('select id from podcasts where feed_url = ?', [url]).first['id'] as int;
    _db.execute('''
      insert into episodes (podcast_id, guid, title, description, published_at, duration_ms, artwork_url, link, youtube_id, added_at,
        source_url, channel_id, channel, live, starts_at)
      values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      on conflict (podcast_id, guid) do update set
        description = case when episodes.description = '' then excluded.description else episodes.description end,
        published_at = iif(episodes.published_within is null, coalesce(episodes.published_at, excluded.published_at), coalesce(excluded.published_at, episodes.published_at)),
        published_within = iif(excluded.published_at is null, episodes.published_within, null),
        channel_id = coalesce(excluded.channel_id, episodes.channel_id), channel = coalesce(excluded.channel, episodes.channel)
    ''', [
      id, 'yt:$videoId', title, description, publishedAt?.millisecondsSinceEpoch, duration?.inMilliseconds, artworkUrl, url, videoId,
      now, url, channelId, channelId == null ? null : channel, live?.name, startsAt?.millisecondsSinceEpoch,
    ]);
    _share(_db, _sourcesOf, [id]);
    _changed();
    return podcast(id)!;
  }

  /// What the video [id]'s own page on YouTube says of it, kept wherever it
  /// is, its title over what listings say: YouTube tests titles on some
  /// viewers there, and the page gives the one the video is known by. A
  /// single video kept as a show takes its name and channel too.
  void youtubeVideoSaid(
    String id, {
    required String title,
    required String? channel,
    required String? channelId,
    required String description,
    required DateTime? publishedAt,
    required Duration? duration,
    required LiveState? live,
    required DateTime? startsAt,
  }) {
    final url = _watchUrl(id);
    _db
      ..execute('''
        update episodes set
          channel_id = coalesce(?1, channel_id), channel = coalesce(?2, channel), live = ?3, starts_at = ?4,
          duration_ms = coalesce(duration_ms, ?5),
          description = case when description = '' then ?6 else description end,
          published_at = iif(published_within is null, coalesce(published_at, ?7), coalesce(?7, published_at)),
          published_within = iif(?7 is null, published_within, null)
        where source_url is ?8 and youtube_id is not null
      ''', [
        channelId, channelId == null ? null : channel, live?.name, startsAt?.millisecondsSinceEpoch,
        duration?.inMilliseconds, description, publishedAt?.millisecondsSinceEpoch, url,
      ])
      ..execute('update episodes set title = ?, page_titled = 1 where source_url is ? and youtube_id is not null', [title, url])
      ..execute('''
        update podcasts set title = ?, author = coalesce(?, author), description = case when description = '' then ? else description end
        where kind is 'youtube' and feed_url is ?
      ''', [title, channel, description, url]);
    _changed();
  }

  /// The single videos in the library, followed or made into podcasts of the
  /// listener's own, that couldn't play yet.
  List<PodcastEpisode> waiting() => _episodes("e.live is not null and p.followed is 1 and p.kind in ('youtube', 'own')");

  /// What YouTube says of [episode]'s video, once played or downloaded: its
  /// title, everywhere, over what listings say ([youtubeVideoSaid]), and
  /// its description and date where the episode has none, as for a video
  /// search or a playlist listed, which say neither. Its date takes the
  /// place of what listings said of it ([listed]), in every show that has it.
  void fillVideoDetails(int episode, {required String? title, required String description, required DateTime publishedAt}) {
    if (title != null) {
      _db.execute('''
        update episodes set title = ?1, page_titled = 1
        where youtube_id is not null and source_url = (select source_url from episodes where id = ?2) and (title is not ?1 or not page_titled)
      ''', [title, episode]);
    }
    final titled = title != null && _db.updatedRows > 0;
    _db.execute('''
      update episodes set published_at = ?, published_within = null
      where published_within is not null and source_url = (select source_url from episodes where id = ?)
    ''', [publishedAt.millisecondsSinceEpoch, episode]);
    final dated = _db.updatedRows > 0;
    final changed = description.isEmpty ? const <Row>[] : _db.select('''
      update episodes set description = ?, published_at = coalesce(published_at, ?)
      where id = ? and description = ''
      returning podcast_id
    ''', [description, publishedAt.millisecondsSinceEpoch, episode]);
    if (changed.isEmpty) {
      if (titled || dated) _changed();
      return;
    }
    // A video kept on its own is a show of one: its description is the show's.
    _db.execute(
      "update podcasts set description = ? where id = ? and kind = 'youtube' and description = ''",
      [description, changed.first['podcast_id']],
    );
    _changed();
  }

  /// The YouTube video [videoId]'s chapters as kept on this device, or null
  /// when YouTube hasn't answered for it yet.
  List<Chapter>? youtubeChapters(String videoId) {
    final row = _db.select('select chapters from youtube_chapters where video_id = ?', [videoId]).firstOrNull;
    if (row == null) return null;
    return [
      for (final c in jsonDecode(row['chapters'] as String) as List)
        if (c case [final int ms, final String title]) (start: Duration(milliseconds: ms), title: title),
    ];
  }

  /// Keeps what YouTube answered for [videoId]'s chapters, none among
  /// them. A video's chapters are kept once: the first answer stays.
  void keepYouTubeChapters(String videoId, List<Chapter> chapters) => _db.execute(
    'insert into youtube_chapters (video_id, chapters) values (?, ?) on conflict (video_id) do nothing',
    [videoId, jsonEncode([for (final c in chapters) [c.start.inMilliseconds, c.title]])],
  );

  /// The YouTube playlist or channel at [url] as a show to look at, not
  /// followed, with what is known of it and no videos yet ([listed]); the
  /// show already there, followed or not. A tab of a channel's is one too
  /// ([Podcast.tabOf]).
  Podcast openYouTubeFeed({
    required String url,
    required String title,
    required String author,
    required String? artworkUrl,
    required bool numbered,
    String? channelId,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    // Looked at again, it's kept from now.
    _db.execute('''
      insert into podcasts (feed_url, kind, title, author, artwork_url, link, subscribed_at, followed, serial, channel_id)
      values (?, 'youtubeFeed', ?, ?, ?, ?, ?, 0, ?, ?)
      on conflict (feed_url) do update set subscribed_at = excluded.subscribed_at where followed = 0
    ''', [url, title, author, artworkUrl, url, now, numbered ? 1 : 0, channelId]);
    final id = _db.select('select id from podcasts where feed_url = ?', [url]).first['id'] as int;
    _changed();
    return podcast(id)!;
  }

  /// What YouTube says of [podcast], a playlist or channel only looked at
  /// so far; what isn't given, and artwork it has, stays.
  void describeYouTubeFeed(
    int podcast, {
    String? title,
    String? author,
    String? description,
    String? artworkUrl,
    String? channelId,
    Set<ChannelTab>? tabs,
  }) {
    _db.execute('''
      update podcasts set title = coalesce(?, title), author = coalesce(?, author),
        description = coalesce(?, description), artwork_url = coalesce(artwork_url, ?),
        channel_id = coalesce(?, channel_id), tabs = coalesce(?, tabs)
      where id = ?
    ''', [title, author, description, artworkUrl, channelId, tabs?.map((t) => t.name).join(' '), podcast]);
    _changed();
  }

  /// An episode the listener made use of, which a listing leaves be.
  static const _touched = '''
    (e.position_ms > 0 or e.played_at is not null or e.download_state != 'none'
      or e.id in (select episode_id from queue)
      or e.id in (select episode_id from now_playing where episode_id is not null))
  ''';

  /// Stores [videos] of [podcast], a playlist or channel being looked at
  /// and not followed, listed from [from] on. A listing starting over
  /// ([from] 0) drops what the last one had beyond these, until it comes
  /// to them again. What a listing says of when one came out stands until
  /// something nearer says it ([_nearer]), and its title until the video's
  /// own page gives one ([youtubeVideoSaid]).
  void listed(int podcast, List<YouTubeVideo> videos, {required int from, required bool numbered}) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _db.execute('begin');
    try {
      if (from == 0) {
        final ids = jsonEncode([for (final v in videos) v.id]);
        const gone = 'podcast_id = ? and youtube_id not in (select value from json_each(?))';
        _db
          ..execute('delete from episodes as e where $gone and not $_touched', [podcast, ids])
          ..execute('update episodes set place = place + $_unlisted, number = number + $_unlisted where $gone and place < $_unlisted', [podcast, ids]);
      }
      final insert = _db.prepare('''
        insert into episodes (podcast_id, guid, title, duration_ms, link, youtube_id, added_at, source_url, number, place, channel_id, channel, live,
          published_at, published_within)
        values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        on conflict (podcast_id, guid) do update set
          title = iif(page_titled, title, excluded.title), duration_ms = coalesce(excluded.duration_ms, duration_ms),
          number = excluded.number, place = excluded.place,
          published_at = iif($_nearer, excluded.published_at, published_at),
          published_within = iif($_nearer, excluded.published_within, published_within),
          channel_id = coalesce(excluded.channel_id, channel_id), channel = coalesce(excluded.channel, channel),
          live = excluded.live, starts_at = iif(excluded.live is 'upcoming', starts_at, null)
      ''');
      for (final (i, v) in videos.indexed) {
        final url = _watchUrl(v.id);
        final place = from + i;
        insert.execute([
          podcast, 'yt:${v.id}', v.title, v.seconds == null ? null : v.seconds! * 1000, url, v.id, now, url,
          numbered ? place + 1 : null, place, v.channelId, v.channel, v.live?.name, ..._published(v.published),
        ]);
        _ended(v, url);
      }
      insert.close();
      _share(_db, _sourcesOf, [podcast]);
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
    _changed();
  }

  /// Whether a listing's date for an episode (`excluded`) says when it came
  /// out more nearly than the one it has: it has none, or one as rough.
  static const _nearer =
    'excluded.published_at is not null and (episodes.published_at is null or episodes.published_within >= coalesce(excluded.published_within, 0))';

  /// [published] as `published_at` and `published_within`.
  static List<int?> _published(RoughDate? published) => switch (published) {
    null => const [null, null],
    (:final at, :final within) => [at.millisecondsSinceEpoch, within == Duration.zero ? null : within.inMilliseconds],
  };

  /// [v], listed as one that plays, was live elsewhere here.
  void _ended(YouTubeVideo v, String url) {
    if (v.live != null) return;
    _db.execute(
      "update episodes set live = null, starts_at = null where source_url = ? and live is not null and podcast_id in (select id from podcasts where kind in ('youtube', 'own'))",
      [url],
    );
  }

  /// Added to the place of a video the listing hasn't come to again.
  static const _unlisted = 1000000;

  /// How many of [podcast]'s videos its last listing had come to.
  int listedCount(int podcast) =>
    _db.select('select count(*) as n from episodes where podcast_id = ? and place < $_unlisted', [podcast]).first['n'] as int;

  /// Stores the videos a YouTube playlist or channel lists now, as
  /// [YouTubeVideo]s in its order, titled as listed now where no video's
  /// own page has titled them, and returns the episodes new to it. The
  /// first listing ([dated] false) is the back catalogue, undated, in its
  /// order, and all but its first few count as
  /// played, as a feed's do, those looked at before following among them;
  /// videos found later are dated when they turned up, so they count as
  /// new. A playlist's
  /// ([numbered]) are numbered in its order, from 1, every time, and the
  /// show is serial: it lists them as the playlist does. Live ones come once
  /// they ended.
  List<PodcastEpisode> youtubeFeedRefreshed(
    int podcast, {
    required String? title,
    required String? artworkUrl,
    String? author,
    String? channelId,
    required List<YouTubeVideo> videos,
    required bool dated,
    required bool numbered,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final added = <int>[];
    var moved = false;
    _db.execute('begin');
    try {
      _db.execute(
        'update podcasts set title = coalesce(?, title), artwork_url = coalesce(?, artwork_url), author = coalesce(?, author), '
        'channel_id = coalesce(?, channel_id), refreshed_at = ?, refresh_error = null, serial = ? where id = ?',
        [title, artworkUrl, author, channelId, now, numbered ? 1 : 0, podcast],
      );
      // Oldest first, so the newest gets the highest id and lists first.
      for (final (i, v) in videos.indexed.toList().reversed) {
        final url = _watchUrl(v.id);
        if (v.live case final live?) {
          // Looked at before it was followed, it may be here.
          _db.execute('update episodes set live = ? where podcast_id = ? and source_url = ?', [live.name, podcast, url]);
          continue;
        }
        _ended(v, url);
        // A video the show has already, uploaded to its Listenjar feed
        // under the feed's guid, is the same episode: one per source.
        final rows = _db.select('''
          insert into episodes (podcast_id, guid, title, published_at, published_within, duration_ms, link, youtube_id, played, added_at,
            source_url, number, place, channel_id, channel)
          values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          on conflict do nothing
          returning id
        ''', [
          podcast, 'yt:${v.id}', v.title, ...dated ? [now, null] : _published(v.published), v.seconds == null ? null : v.seconds! * 1000,
          url, v.id, !dated && i >= _newestCount ? 1 : 0, now, url, numbered ? i + 1 : null, dated ? null : i, v.channelId, v.channel,
        ]);
        // Renamed on YouTube since, as far as a listing can say.
        if (rows.isEmpty) {
          _db.execute(
            'update episodes set title = ?1 where podcast_id = ?2 and source_url = ?3 and title is not ?1 and not page_titled',
            [v.title, podcast, url],
          );
        }
        // The stream it was when last looked at has ended.
        final ended = rows.isNotEmpty ? const <Row>[] : _db.select('''
          update episodes set live = null, starts_at = null, duration_ms = coalesce(?1, duration_ms), added_at = ?2,
            published_at = coalesce(?3, published_at), published_within = iif(?3 is null, published_within, null),
            number = ?4, place = case when ?5 then null else place end
          where podcast_id = ?6 and source_url = ?7 and live is not null
          returning id
        ''', [v.seconds == null ? null : v.seconds! * 1000, now, dated ? now : null, numbered ? i + 1 : null, dated ? 1 : 0, podcast, url]);
        if (rows.isNotEmpty) {
          added.add(rows.first['id'] as int);
        } else if (dated && ended.isNotEmpty) {
          added.add(ended.first['id'] as int);
        } else if (!dated) {
          // Looked at before it was followed.
          _db.execute('''
            update episodes as e set number = ?, place = ?, played = case when ? and not $_touched then 1 else played end
            where podcast_id = ? and source_url = ?
          ''', [numbered ? i + 1 : null, i, i >= _newestCount ? 1 : 0, podcast, url]);
        } else if (numbered) {
          // Moved in the playlist.
          _db.execute('update episodes set number = ? where podcast_id = ? and source_url = ? and number is not ?', [i + 1, podcast, url, i + 1]);
          moved |= _db.updatedRows > 0;
        }
      }
      if (added.isNotEmpty || moved) _changedNow(podcast, now);
      _share(_db, _sourcesOf, [podcast]);
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
    _changed();
    return [for (final id in added) ?episode(id)];
  }

  // Podcasts of the listener's own on this device.

  /// Makes a podcast of the listener's own, empty until they add videos:
  /// the Listenjar feed [cloudFeedId] already, when it has one, else this
  /// device's until it gets one (cloud_shows.dart).
  Podcast createOwn(String title, {String? cloudFeedId, String? artworkUrl}) {
    final now = DateTime.now();
    final rows = _db.select('''
      insert into podcasts (feed_url, kind, title, author, artwork_url, subscribed_at, refreshed_at, followed, cloud_feed_id)
      values (?, 'own', ?, 'Podcast of your own', ?, ?, ?, 1, ?)
      returning id
    ''', [
      'listenjar:own:${cloudFeedId ?? now.microsecondsSinceEpoch}', title, artworkUrl, now.millisecondsSinceEpoch,
      now.millisecondsSinceEpoch, cloudFeedId,
    ]);
    _changed();
    return podcast(rows.first['id'] as int)!;
  }

  /// The podcast of the listener's own that is the Listenjar feed [feedId].
  Podcast? ownByFeed(String feedId) => _podcasts.where((p) => p.isOwn && p.cloudFeedId == feedId).firstOrNull;

  /// The videos of [podcast], a podcast of the listener's own, by their
  /// source, and whether its Listenjar feed was seen to have each.
  Map<String, ({int id, bool inFeed})> ownVideos(int podcast) => {
    for (final r in _db.select('select id, source_url, feed_at from episodes where podcast_id = ? and source_url is not null', [podcast]))
      r['source_url'] as String: (id: r['id'] as int, inFeed: r['feed_at'] != null),
  };

  /// [episodes] of a podcast of the listener's own are in its Listenjar
  /// feed: a video it loses after this was removed on another device.
  void inFeed(Iterable<int> episodes) {
    final ids = [...episodes];
    if (ids.isEmpty) return;
    _db.execute(
      'update episodes set feed_at = ? where feed_at is null and id in (select value from json_each(?))',
      [DateTime.now().millisecondsSinceEpoch, jsonEncode(ids)],
    );
  }

  /// Adds the YouTube video [videoId] to [podcast], a podcast of the
  /// listener's own, dated [addedAt] (now by default), as Listenjar Cloud
  /// dates what is added to one there. Null when it's already there,
  /// streaming or uploaded to its Listenjar feed: one episode per source.
  /// Played from search and not in the library until now, it is that same
  /// episode: where the listener is in it, its download and its place in Up
  /// Next come along, and it plays on.
  PodcastEpisode? addOwnVideo(
    int podcast, {
    required String videoId,
    required String title,
    Duration? duration,
    DateTime? addedAt,
    LiveState? live,
    bool inFeed = false,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final added = addedAt?.millisecondsSinceEpoch ?? now;
    final url = _watchUrl(videoId);
    const lookedUp = "select id from podcasts where feed_url is ? and kind is 'youtube' and followed is 0";
    ResultSet rows;
    _db.execute('begin');
    try {
      rows = _db.select('''
        update or ignore episodes set podcast_id = ?, published_at = ?, published_within = null, added_at = ?, source_url = ?
        where podcast_id is ($lookedUp)
        returning id
      ''', [podcast, added, now, url, url]);
      if (rows.isNotEmpty) {
        _db.execute('delete from podcasts where id is ($lookedUp)', [url]);
      } else {
        rows = _db.select('''
          insert into episodes (podcast_id, guid, title, published_at, duration_ms, link, youtube_id, added_at, source_url, live, feed_at)
          values (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          on conflict do nothing
          returning id
        ''', [podcast, 'yt:$videoId', title, added, duration?.inMilliseconds, url, videoId, now, url, live?.name, inFeed ? now : null]);
      }
      _share(_db, _sourcesOf, [podcast]);
      _db.execute('commit');
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
    _changed();
    return rows.isEmpty ? null : episode(rows.first['id'] as int);
  }

  /// Takes [episode] out of a podcast of the listener's own.
  void removeEpisode(int episode) {
    _db.execute('delete from episodes where id = ?', [episode]);
    _changed();
  }

  void setArtwork(int podcast, String? artworkUrl) {
    _db.execute('update podcasts set artwork_url = ? where id = ?', [artworkUrl, podcast]);
    _changed();
  }

  static String _watchUrl(String videoId) => 'https://www.youtube.com/watch?v=$videoId';

  /// Stops following [podcast]; returns its downloads' files to delete.
  List<String> unsubscribe(int podcast) {
    final files = [
      for (final row in _db.select('select download_path, video_path from episodes where podcast_id = ?', [podcast])) ...{
        ?row['download_path'] as String?,
        ?row['video_path'] as String?,
      },
    ];
    _db.execute('delete from podcasts where id = ?', [podcast]);
    _changed();
    return files;
  }

  void setAutoDownload(int podcast, bool on) {
    _db.execute('update podcasts set auto_download = ? where id = ?', [on ? 1 : 0, podcast]);
    _changed();
  }

  /// Its tab in Now Playing ([Podcast.watch]).
  void setWatch(int podcast, bool watch) {
    _db.execute('update podcasts set watch = ? where id = ?', [watch ? 1 : 0, podcast]);
    _changed();
  }

  /// Links [podcast], a podcast of the listener's own, to its Listenjar
  /// feed, or unlinks it. A show linked to a feed is made of sources from
  /// then on, its episodes keyed by theirs ([_keySources]).
  void setCloudFeed(int podcast, String? feedId) {
    _db.execute('begin');
    try {
      _db.execute('update podcasts set cloud_feed_id = ? where id = ?', [feedId, podcast]);
      final files = feedId == null ? const <String>[] : _keySources(_db, podcast);
      _share(_db, _sourcesOf, [podcast]);
      _db.execute('commit');
      for (final path in files) {
        File('${directory.path}/$path').delete().ignore();
      }
    } catch (_) {
      _db.execute('rollback');
      rethrow;
    }
    _changed();
  }

  // Listening.

  /// The length the player found, when the feed didn't say or was wrong.
  void setDuration(int episode, Duration duration) =>
    _db.execute('update episodes set duration_ms = ? where id = ?', [duration.inMilliseconds, episode]);

  /// Saves where the listener is in [episode], quietly: the position moves
  /// every few seconds while playing and nothing on screen lists by it.
  /// Where they were already isn't a play: an episode left loaded for days
  /// mustn't take the place they got to on another device since. Each play is
  /// later than the last, whatever this device's clock says.
  void savePosition(int episode, Duration position, {bool notify = false}) {
    _db.execute(
      'update episodes set position_ms = ?, played_at = max(?, coalesce(played_at, 0) + 1) where id = ? and position_ms is not ?',
      [position.inMilliseconds, DateTime.now().millisecondsSinceEpoch, episode, position.inMilliseconds],
    );
    _share(_db, 'select source_url from episodes where id = ? and source_url is not null', [episode]);
    if (notify) _changed();
  }

  void setPlayed(Iterable<int> episodes, bool played) {
    final ids = episodes.toList();
    if (ids.isEmpty) return;
    final mark = played ? 1 : 0;
    _db.execute(
      'update episodes set played = ?, position_ms = 0, played_at = max(?, coalesce(played_at, 0) + 1) '
      'where (played is not ? or position_ms is not 0) and id in (${List.filled(ids.length, '?').join(',')})',
      [mark, DateTime.now().millisecondsSinceEpoch, mark, ...ids],
    );
    _share(_db, 'select source_url from episodes where source_url is not null and id in (${List.filled(ids.length, '?').join(',')})', ids);
    if (played) {
      _db.execute('''
        delete from queue where episode_id in (
          select s.id from episodes s join episodes o on o.id in (${List.filled(ids.length, '?').join(',')})
            and (s.id = o.id or s.source_url = o.source_url)
        )
      ''', ids);
    }
    _changed();
  }

  /// Marks [podcast]'s every episode. All unplayed, one the listener is
  /// partway through keeps their place: it wasn't played.
  void setAllPlayed(int podcast, bool played) => setPlayed(
    [
      for (final row in _db.select('select id from episodes where podcast_id = ? and (? or played = 1)', [podcast, played ? 1 : 0]))
        row['id'] as int,
    ],
    played,
  );

  int? get nowPlaying => _db.select('select episode_id from now_playing where id = 1').firstOrNull?['episode_id'] as int?;

  set nowPlaying(int? episode) =>
    _db.execute('insert into now_playing (id, episode_id) values (1, ?) on conflict (id) do update set episode_id = excluded.episode_id', [episode]);

  // Up Next.

  /// Puts [episode] first in Up Next.
  void playNext(int episode) {
    final first = _db.select('select min(position) as p from queue').first['p'] as num?;
    // In another show's place.
    _db.execute('delete from queue where episode_id in ($_same) and episode_id is not ?', [episode, episode]);
    _db.execute(
      'insert into queue (episode_id, position) values (?, ?) on conflict (episode_id) do update set position = excluded.position',
      [episode, (first ?? 1) - 1],
    );
    _changed();
  }

  /// Puts [episodes] at the end of Up Next, in order.
  void playLast(Iterable<int> episodes) {
    var last = (_db.select('select max(position) as p from queue').first['p'] as num?) ?? 0;
    for (final id in episodes) {
      if (queued(id)) continue;
      _db.execute('insert into queue (episode_id, position) values (?, ?) on conflict (episode_id) do nothing', [id, ++last]);
    }
    _changed();
  }

  void dequeue(int episode) {
    _db.execute('delete from queue where episode_id in ($_same)', [episode]);
    _changed();
  }

  /// Moves the episode at [from] in Up Next to [to].
  void reorder(int from, int to) {
    final ids = [for (final e in queue) e.id];
    if (from < 0 || from >= ids.length) return;
    final moved = ids.removeAt(from);
    ids.insert(to.clamp(0, ids.length), moved);
    _db.execute('begin');
    for (final (i, id) in ids.indexed) {
      _db.execute('update queue set position = ? where episode_id = ?', [i.toDouble(), id]);
    }
    _db.execute('commit');
    _changed();
  }

  void clearQueue() {
    _db.execute('delete from queue');
    _changed();
  }

  /// Takes the first episode off Up Next.
  PodcastEpisode? takeNext() {
    final next = queue.firstOrNull;
    if (next != null) dequeue(next.id);
    return next;
  }

  // Downloads.

  /// Says how the download of [episode] itself goes, not of the same video's
  /// in another show ([PodcastEpisode.downloadId]).
  void setDownload(
    int episode,
    DownloadState state, {
    String? path,
    String? videoPath,
    bool? video,
    double? progress,
    String? error,
    bool notify = true,
  }) {
    _db.execute('''
      update episodes set download_state = ?, download_path = coalesce(?, download_path),
        video_path = coalesce(?, video_path), download_video = coalesce(?, download_video),
        download_progress = coalesce(?, download_progress), download_error = ?,
        downloaded_at = case when ? = 'done' and download_state != 'done' then ? else downloaded_at end
      where id = ?
    ''', [
      state.name, path, videoPath, switch (video) { null => null, true => 1, false => 0 }, progress, error, state.name,
      DateTime.now().millisecondsSinceEpoch, episode,
    ]);
    if (state == DownloadState.none) {
      _db.execute(
        'update episodes set download_path = null, video_path = null, download_video = 0, download_progress = 0 where id = ?',
        [episode],
      );
    }
    if (notify) _changed();
  }

  /// [episode]'s picture is no longer on this device.
  void forgetVideo(int episode) {
    _db.execute('update episodes set video_path = null, download_video = 0 where id = ?', [episode]);
    _changed();
  }

  /// The same video as [episode], whose own download is whole, in another
  /// show the listener follows.
  PodcastEpisode? downloadHeir(PodcastEpisode episode) => episode.sourceUrl == null || episode.downloadState != DownloadState.done
    ? null
    : _episodes(
        'e.source_url = ? and e.podcast_id is not ? and p.followed is 1 and e.youtube_id is not null',
        [episode.sourceUrl, episode.podcastId],
        'e.id',
        1,
      ).firstOrNull;

  /// [from]'s download is [to]'s from now on, in the files [paths] names:
  /// its sound's and its picture's.
  void handDownload(int from, int to, ({String? sound, String? video}) paths) {
    _db
      ..execute('''
        update episodes set download_state = o.download_state, download_path = ?, video_path = ?, download_video = o.download_video,
          download_progress = o.download_progress, downloaded_at = o.downloaded_at
        from episodes o where o.id = ? and episodes.id = ?
      ''', [paths.sound, paths.video, from, to])
      ..execute("update episodes set download_state = 'none', download_path = null, video_path = null, download_video = 0, download_progress = 0 where id = ?", [from]);
    _changed();
  }

  /// Where [episode]'s download is on this device. Paths are kept relative
  /// to [directory], which iOS moves between launches.
  File? downloadFile(PodcastEpisode episode) => switch (episode.downloadPath) {
    final path? => File('${directory.path}/$path'),
    null => null,
  };

  /// Where [episode]'s picture is on this device.
  File? videoFile(PodcastEpisode episode) => switch (episode.videoPath) {
    final path? => File('${directory.path}/$path'),
    null => null,
  };

  /// [episode]'s files on this device.
  Set<String> downloadPaths(PodcastEpisode episode) => {?episode.downloadPath, ?episode.videoPath};

  /// The bytes [episode]'s files take on this device.
  int downloadBytes(PodcastEpisode episode) => downloadPaths(episode).fold(0, (sum, path) {
    try {
      return sum + File('${directory.path}/$path').lengthSync();
    } on FileSystemException {
      return sum;
    }
  });

  /// Finished downloads, the longest unused first.
  List<StoredDownload> storedDownloads() => [
    for (final r in _db.select('''
      select $_episodeColumns, e.played_at,
        max(coalesce(e.played_at, 0), coalesce(e.downloaded_at, e.added_at)) as last_used
      from episodes e $_joined
      where e.download_state in ('done', 'failed') and (e.download_path is not null or e.video_path is not null)
      order by last_used, e.id
    '''))
      (episode: _episode(r), playedAt: _time(r['played_at']), lastUsed: _time(r['last_used'])!),
  ];

  /// Downloads that were running when the app last stopped.
  List<PodcastEpisode> unfinishedDownloads() =>
    _episodes("e.download_state in ('queued', 'downloading')", const [], 'e.id');

  // Settings.

  void updateSettings(PlayerSettings s) {
    final kv = {
      'speed': '${s.speed}',
      'skip_back': '${s.skipBack.inSeconds}',
      'skip_forward': '${s.skipForward.inSeconds}',
      'remote_skips': '${s.remoteSkips}',
      'auto_download': '${s.autoDownload}',
      'wifi_only': '${s.wifiOnly}',
      'remove_played_after': '${s.removePlayedAfter?.inSeconds ?? -1}',
      'remove_unplayed_after': '${s.removeUnplayedAfter?.inSeconds ?? -1}',
      'storage_limit_bytes': '${s.storageLimit ?? 0}',
      'download_video': '${s.downloadVideo}',
    };
    for (final MapEntry(:key, :value) in kv.entries) {
      _set(key, value);
    }
    _changed();
  }

  /// How wide the listener made the sidebar (shell.dart); null until they do.
  double? get sidebarWidth => _sidebarWidth;

  /// The window already shows it, so nobody is told.
  set sidebarWidth(double? width) {
    _sidebarWidth = width;
    if (width == null) {
      _db.execute("delete from settings where key = 'sidebar_width'");
    } else {
      _set('sidebar_width', '$width');
    }
  }

  /// Whether Search (search_page.dart) last asked YouTube, not the podcast
  /// directory. Search already shows it, so nobody is told.
  bool get searchesYouTube => _searchesYouTube;
  set searchesYouTube(bool youtube) {
    if (youtube == _searchesYouTube) return;
    _set('searches_youtube', '${_searchesYouTube = youtube}');
  }

  /// Whether it last asked the directory for episodes, not shows.
  bool get searchesEpisodes => _searchesEpisodes;
  set searchesEpisodes(bool episodes) {
    if (episodes == _searchesEpisodes) return;
    _set('searches_episodes', '${_searchesEpisodes = episodes}');
  }

  /// How Library draws the shows. Library already shows it, so only it is
  /// told.
  ShowsView get showsView => _showsView;
  set showsView(ShowsView view) {
    if (view == _showsView) return;
    _set('shows_view', (_showsView = view).name);
    notifyListeners();
  }

  /// The order of [podcasts].
  LibraryOrder get showOrder => _showOrder;
  set showOrder(LibraryOrder order) {
    if (order == _showOrder) return;
    _set('show_order', (_showOrder = order).name);
    _followed = _ordered(_followed);
    notifyListeners();
  }

  /// [shows], which come newest episode first, in [showOrder]. By name, a
  /// leading "The" doesn't count, as in a record shop.
  List<Podcast> _ordered(Iterable<Podcast> shows) {
    String name(Podcast p) => p.title.trim().toLowerCase().replaceFirst(RegExp(r'^the\s+'), '');
    return switch (_showOrder) {
      LibraryOrder.latest => [...shows]..sort((a, b) => (b.latestAt ?? b.subscribedAt).compareTo(a.latestAt ?? a.subscribedAt)),
      LibraryOrder.name => [...shows]..sort((a, b) => name(a).compareTo(name(b))),
      LibraryOrder.followed => [...shows]..sort((a, b) => b.subscribedAt.compareTo(a.subscribedAt)),
    };
  }

  void _set(String key, String value) =>
    _db.execute('insert into settings (key, value) values (?, ?) on conflict (key) do update set value = excluded.value', [key, value]);

  @override
  void dispose() {
    _db.close();
    super.dispose();
  }
}

/// A YouTube video's thumbnail: 320×180, with no letterbox bars, and there
/// for every video.
String videoThumbnail(String videoId) => 'https://i.ytimg.com/vi/$videoId/mqdefault.jpg';
