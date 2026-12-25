// YouTube.js's YT (src/parser/youtube/): the pages Innertube returns. Only
// the properties Listenjar reads so far; add others by their upstream names.
// ignore_for_file: non_constant_identifier_names
import 'package:cancellation_token/cancellation_token.dart';
import 'package:meta/meta.dart';

import 'engine.dart' if (dart.library.js_interop) 'engine_web.dart';
import 'innertube.dart';
import 'json.dart';
import 'misc.dart';
import 'yt_nodes.dart' as YTNodes; // ignore: library_prefixes

/// `basic_info`: the player response's video details and microformat.
final class BasicInfo {
  BasicInfo._(Json m)
    : id = string(m['id']) ?? '',
      channel_id = string(m['channel_id']),
      title = string(m['title']),
      duration = number(m['duration']),
      short_description = string(m['short_description']),
      thumbnail = Thumbnail.listFromJson(m['thumbnail']),
      author = string(m['author']),
      view_count = integer(m['view_count']),
      is_live = boolean(m['is_live']),
      is_upcoming = boolean(m['is_upcoming']),
      is_post_live_dvr = boolean(m['is_post_live_dvr']),
      start_timestamp = date(m['start_timestamp']),
      is_private = boolean(m['is_private']);
  final String id;
  final String? channel_id;
  final String? title;
  final num? duration;
  final String? short_description;
  final List<Thumbnail> thumbnail;
  final String? author;
  final int? view_count;
  final bool? is_live;
  final bool? is_upcoming;

  /// A live stream that has ended, which YouTube still serves as live
  /// segments, with no length, until it has processed it.
  final bool? is_post_live_dvr;

  /// When a live stream began, or is to.
  final DateTime? start_timestamp;
  final bool? is_private;
}

final class IPlayabilityStatus {
  IPlayabilityStatus._(Json m)
    : status = string(m['status']) ?? '',
      reason = string(m['reason']) ?? '',
      error_screen = YTNodes.YTNode.fromJson(m['error_screen']),
      embeddable = boolean(m['embeddable']) ?? false;

  /// The playability status an InnertubeError carries in its `info`.
  static IPlayabilityStatus? fromJson(Object? raw) => switch (mapOrNull(raw)) {
    final m? when m['status'] is String => IPlayabilityStatus._(m),
    _ => null,
  };

  /// `OK`, `ERROR`, `UNPLAYABLE`, `LOGIN_REQUIRED`, `LIVE_STREAM_OFFLINE`…
  final String status;
  final String reason;
  final YTNodes.YTNode? error_screen;
  final bool embeddable;
}

final class IStreamingData {
  IStreamingData._(YouTubei yt, Json m)
    : expires = date(m['expires']),
      formats = [for (final f in list(m['formats'])) Format.fromJson(yt, f)],
      adaptive_formats = [for (final f in list(m['adaptive_formats'])) Format.fromJson(yt, f)];
  final DateTime? expires;
  final List<Format> formats;
  final List<Format> adaptive_formats;
}

/// `page[0]`: the player response, of which bindings.js keeps the
/// microformat.
final class IPlayerResponse {
  IPlayerResponse._(Json m) : microformat = YTNodes.YTNode.fromJson(m['microformat']);
  final YTNodes.YTNode? microformat;
}

final class VideoInfo {
  VideoInfo._(YouTubei yt, Json m)
    : basic_info = BasicInfo._(map(m['basic_info'])),
      playability_status = switch (mapOrNull(m['playability_status'])) {
        final s? => IPlayabilityStatus._(s),
        null => null,
      },
      streaming_data = switch (mapOrNull(m['streaming_data'])) {
        final s? => IStreamingData._(yt, s),
        null => null,
      },
      page = [for (final p in list(m['page'])) IPlayerResponse._(map(p))],
      player_overlays = YTNodes.YTNode.fromJson(m['player_overlays']) as YTNodes.PlayerOverlay?,
      captions = switch (mapOrNull(m['captions'])) {
        final c? => PlayerCaptionsTracklist._(c),
        null => null,
      },
      cpn = string(m['cpn']) ?? '',
      preroll_ads_ms = integer(m['preroll_ads_ms']) ?? 0;

  @internal
  static VideoInfo fromJson(YouTubei yt, Object? raw) => VideoInfo._(yt, map(raw));

  final BasicInfo basic_info;
  final IPlayabilityStatus? playability_status;
  final IStreamingData? streaming_data;
  final List<IPlayerResponse> page;

  /// From the next response, which only `getInfo` asks for: of the overlay,
  /// its player bar.
  final YTNodes.PlayerOverlay? player_overlays;

  /// The client playback nonce this info's streams are requested with.
  final String cpn;

  /// The player response's captions: its tracks, and what YouTube translates
  /// them to.
  final PlayerCaptionsTracklist? captions;

  /// How long the ads before the video last, in milliseconds. A signed-in
  /// account's streams are refused (403) until they would be over.
  final int preroll_ads_ms;
}

/// `PlayerCaptionsTracklist` (src/parser/classes/PlayerCaptionsTracklist.ts).
final class PlayerCaptionsTracklist {
  PlayerCaptionsTracklist._(Json m)
    : caption_tracks = [for (final t in list(m['caption_tracks'])) CaptionTrackData._(map(t))],
      translation_languages = [
        for (final l in list(m['translation_languages']))
          (language_code: string(map(l)['language_code']) ?? '', language_name: Text.fromJson(map(l)['language_name'])?.text ?? ''),
      ];
  final List<CaptionTrackData> caption_tracks;
  final List<({String language_code, String language_name})> translation_languages;
}

/// `CaptionTrackData`: one track of captions, at [base_url] (YouTube's links
/// expire, as its streams' do).
final class CaptionTrackData {
  CaptionTrackData._(Json m)
    : base_url = string(m['base_url']) ?? '',
      name = Text.fromJson(m['name'])?.text ?? '',
      vss_id = string(m['vss_id']) ?? '',
      language_code = string(m['language_code']) ?? '',
      kind = string(m['kind']),
      is_translatable = boolean(m['is_translatable']) ?? false;
  final String base_url;
  final String name;
  final String vss_id;
  final String language_code;

  /// `asr` for YouTube's speech recognition, `frc` forced; null for the
  /// creator's own.
  final String? kind;
  final bool is_translatable;
}

final class Search {
  Search._(Json m)
    : results = YTNodes.YTNode.listFromJson(m['results']),
      estimated_results = integer(m['estimated_results']) ?? 0,
      has_continuation = boolean(m['has_continuation']) ?? false;

  @internal
  static Search fromJson(Object? raw) => Search._(map(raw));

  final List<YTNodes.YTNode> results;
  final int estimated_results;
  final bool has_continuation;
}

/// A playlist's `info`.
final class PlaylistInfo {
  PlaylistInfo._(Json m)
    : title = string(m['title']),
      description = string(m['description']),
      author = Author.fromJson(m['author']),
      thumbnails = Thumbnail.listFromJson(m['thumbnails']),
      total_items = string(m['total_items']);
  final String? title;
  final String? description;
  final Author? author;
  final List<Thumbnail> thumbnails;
  final String? total_items;
}

/// A playlist's `page`: of the browse response, its alerts.
final class IBrowseResponse {
  IBrowseResponse._(Json m) : alerts = YTNodes.YTNode.listFromJson(m['alerts']);
  final List<YTNodes.YTNode> alerts;
}

/// An order a playlist's page offers in its sort menu.
final class SortFilter {
  SortFilter._(Json m) : title = string(m['title']), is_selected = boolean(m['is_selected']) ?? false, params = string(m['params']);

  /// As YouTube words it in the session's language: `Latest`, `Popular`…
  final String? title;
  final bool is_selected;

  /// The browse parameters that ask for it, percent-encoded as in YouTube's
  /// links. Null for the creator's own order.
  final String? params;
}

/// One page of a playlist, live in YouTube.js until this object is collected.
final class Playlist {
  Playlist._(this._yt, Json m)
    : _handle = m[r'$handle']! as int,
      info = PlaylistInfo._(map(m['info'])),
      items = YTNodes.YTNode.listFromJson(m['items']),
      shorts = YTNodes.YTNode.listFromJson(m['shorts']).whereType<YTNodes.ShortsLockupView>().toList(),
      sort_filters = [for (final f in list(m['sort_filters'])) SortFilter._(map(f))],
      has_continuation = boolean(m['has_continuation']) ?? false,
      is_complete = boolean(m['is_complete']) ?? false,
      page = IBrowseResponse._(map(m['page'])) {
    retainHandle(_yt, this, _handle);
  }

  @internal
  static Playlist fromJson(YouTubei yt, Object? raw) => Playlist._(yt, map(raw));

  /// `new YT.Playlist(actions, data, already_parsed)`: a playlist from a
  /// browse response, such as one [Actions.execute] got with parameters of
  /// its own.
  static Future<Playlist> create(Actions actions, ApiResponse data, {bool already_parsed = false, CancellationToken? token}) async {
    if (!identical(actions.yt, data.yt)) throw StateError('ApiResponse belongs to another YouTube runtime');
    return Playlist._(actions.yt, map(await callYouTubei(actions.yt, '__bridge.newPlaylist', {'data': data.handle, 'already_parsed': already_parsed}, token: token)));
  }

  final YouTubei _yt;
  final int _handle;

  final PlaylistInfo info;

  /// The listing in source order: PlaylistVideo and LockupView nodes, and
  /// any other node as YouTube.js parsed it.
  final List<YTNodes.YTNode> items;

  /// Of its `videos`, the Shorts: a playlist of Shorts alone has them in a
  /// grid, which YouTube.js doesn't list and [is_complete] doesn't vouch for.
  final List<YTNodes.ShortsLockupView> shorts;

  /// The orders its first page offers, the one it's in selected: none for a
  /// playlist without a sort menu, or a later page.
  final List<SortFilter> sort_filters;
  final bool has_continuation;

  /// Whether every member YouTube.js read survived parsing (a fork
  /// extension).
  final bool is_complete;
  final IBrowseResponse page;

  Future<Playlist> getContinuation({CancellationToken? token}) async =>
    Playlist._(_yt, map(await callYouTubei(_yt, '__bridge.getContinuation', {'playlist': _handle}, token: token)));
}

/// A channel's `metadata`: its ChannelMetadata with its microformat.
final class ChannelMetadata {
  ChannelMetadata._(Json m)
    : title = string(m['title']),
      description = string(m['description']),
      url = string(m['url']),
      external_id = string(m['external_id']),
      vanity_channel_url = string(m['vanity_channel_url']),
      avatar = Thumbnail.listFromJson(m['avatar']),
      thumbnail = Thumbnail.listFromJson(m['thumbnail']);
  final String? title;
  final String? description;
  final String? url;
  final String? external_id;
  final String? vanity_channel_url;
  final List<Thumbnail> avatar;
  final List<Thumbnail> thumbnail;
}

/// A channel's page, live in YouTube.js until this object is collected.
final class Channel {
  Channel._(this._yt, Json m)
    : _handle = m[r'$handle']! as int,
      metadata = ChannelMetadata._(map(m['metadata'])),
      tab_urls = list(m['tab_urls']).whereType<String>().toSet() {
    retainHandle(_yt, this, _handle);
  }

  @internal
  static Channel fromJson(YouTubei yt, Object? raw) => Channel._(yt, map(raw));

  final YouTubei _yt;
  final int _handle;

  final ChannelMetadata metadata;

  /// What `hasTabWithURL` answers yes to: `videos`, `shorts`, `streams`,
  /// `playlists`…
  final Set<String> tab_urls;

  Future<Feed> getTabByURL(String url, {CancellationToken? token}) async =>
    Feed._(_yt, map(await callYouTubei(_yt, '__bridge.getTabByURL', {'channel': _handle, 'url': url}, token: token)));
}

/// One page of a channel's tab, live in YouTube.js until this object is
/// collected.
final class Feed {
  Feed._(this._yt, Json m)
    : _handle = m[r'$handle']! as int,
      playlists = YTNodes.YTNode.listFromJson(m['playlists']),
      shorts = YTNodes.YTNode.listFromJson(m['shorts']).whereType<YTNodes.ShortsLockupView>().toList(),
      has_continuation = boolean(m['has_continuation']) ?? false {
    retainHandle(_yt, this, _handle);
  }

  final YouTubei _yt;
  final int _handle;

  /// LockupView and Playlist nodes, and others as YouTube.js parsed them.
  final List<YTNodes.YTNode> playlists;

  /// Of its `videos`, the Shorts.
  final List<YTNodes.ShortsLockupView> shorts;
  final bool has_continuation;

  Future<Feed> getContinuation({CancellationToken? token}) async =>
    Feed._(_yt, map(await callYouTubei(_yt, '__bridge.getFeedContinuation', {'feed': _handle}, token: token)));
}
