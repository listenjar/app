// Thin bindings to the live YouTube.js API. Dart's classes (lib/src/) mirror
// YouTube.js's: each Dart method calls the upstream method of the same name
// here and gets back what it returned, serialized by __serialize. They never
// build YouTube requests or parse responses themselves. Objects a later call
// needs (formats, the player, playlists, API responses) stay here behind
// numeric handles until the Dart object holding them is collected.
const __handles = new Map(); let __nextHandle = 0; let __innertube;
const __retain = value => { const id = ++__nextHandle; __handles.set(id, value); return id; };
const __live = handle => {
  if (!__handles.has(handle)) throw new Error('Released YouTube.js object');
  return __handles.get(handle);
};
// Where Platform's Cache keeps files; set before YouTube.js builds one.
let __cacheDirectory = '';

// A YouTube.js value as JSON: data properties and getters, by the names
// YouTube.js gives them. Text is its `text`, and where it leads when that's a
// page to browse; Formats, Players and pages a later call continues from
// carry a `$handle`.
const __serialize = (value, seen = new Set()) => {
  if (value === undefined || value === null) return null;
  switch (typeof value) {
    case 'string': case 'boolean': return value;
    case 'number': return Number.isFinite(value) ? value : null;
    case 'bigint': return String(value);
    case 'function': case 'symbol': return undefined;
  }
  if (value instanceof Date) return Number.isNaN(value.getTime()) ? null : value.toISOString();
  if (value instanceof ArrayBuffer || ArrayBuffer.isView(value)) return undefined;
  if (value instanceof YouTubeJS.Misc.Text) {
    const text = {text: value.text ?? null};
    const {endpoint} = value;
    if (endpoint?.payload?.browseId) text.endpoint = {type: endpoint.type, name: endpoint.name ?? null, payload: __serialize(endpoint.payload, seen), metadata: __serialize(endpoint.metadata, seen)};
    return text;
  }
  // Its `data` is the player's whole solver script.
  if (value instanceof YouTubeJS.Player) return {$handle: __retain(value), player_id: value.player_id, signature_timestamp: value.signature_timestamp, po_token: value.po_token ?? null, url: value.url};
  if (seen.has(value)) return null;
  seen.add(value);
  try {
    if (Array.isArray(value)) return value.map(v => __serialize(v, seen) ?? null);
    const out = {};
    if (value instanceof YouTubeJS.Misc.Format) out.$handle = __retain(value);
    for (const key of Object.keys(value)) {
      const v = __serialize(value[key], seen);
      if (v !== undefined) out[key] = v;
    }
    // Getters (Video's is_live, duration) live on the prototypes.
    for (let proto = Object.getPrototypeOf(value); proto && proto !== Object.prototype; proto = Object.getPrototypeOf(proto)) {
      for (const [key, d] of Object.entries(Object.getOwnPropertyDescriptors(proto))) {
        if (!d.get || key in out || key.startsWith('_')) continue;
        try {
          const v = __serialize(value[key], seen);
          if (v !== undefined) out[key] = v;
        } catch { /* a getter that needs what this value lacks */ }
      }
    }
    return out;
  } finally {
    seen.delete(value);
  }
};
// The orders a playlist's page offers, in the sheet its sort chip opens, and
// the browse parameters that ask for each. None where it has no such chip.
const __sortFilters = playlist => (playlist.memo.get('ChipView') ?? [])
  .flatMap(chip => chip.tap_command?.command?.inline_content?.content?.items ?? [])
  .map(({title, is_selected, renderer_context}) => {
    const command = renderer_context?.command_context?.on_tap?.command;
    const browse = (command?.commands ?? [command]).find(c => c?.type === 'BrowseEndpoint');
    return {title: title?.toString() ?? null, is_selected, params: browse?.buildRequest().params ?? null};
  });
const __playlist = playlist => ({
  $handle: __retain(playlist), info: __serialize(playlist.info), items: __serialize(playlist.items),
  // Beside `items`, only a playlist of Shorts has any: they sit in a grid.
  shorts: __serialize(playlist.videos.filter(v => v.type === 'ShortsLockupView')),
  sort_filters: __sortFilters(playlist),
  has_continuation: playlist.has_continuation, is_complete: playlist.is_complete,
  page: {alerts: __serialize(playlist.page?.alerts ?? [])},
});
// A page of a channel's tab: its playlists, and the Shorts among its videos.
const __feed = feed => ({
  $handle: __retain(feed), playlists: __serialize(feed.playlists),
  shorts: __serialize(feed.videos.filter(v => v.type === 'ShortsLockupView')),
  has_continuation: feed.has_continuation,
});
const __videoInfo = info => ({
  basic_info: __serialize(info.basic_info), playability_status: __serialize(info.playability_status),
  streaming_data: __serialize(info.streaming_data), page: [{microformat: __serialize(info.page[0]?.microformat)}], cpn: info.cpn,
  captions: __serialize(info.captions), preroll_ads_ms: info.preroll_ads_ms ?? 0,
});
const __session = session => ({user_agent: session.user_agent, logged_in: session.logged_in, player: __serialize(session.player)});

globalThis.__bridge = {
  async create({cache, ...config}) {
    // Platform's Cache asks the caller (engine.dart's cache asks), which
    // keeps files as YouTube.js's Node cache does.
    class Cache {
      #directory = __cacheDirectory;
      get cache_dir() { return this.#directory; }
      async get(key) { return (await ask('cacheGet', {directory: this.#directory, key})).bytes; }
      async set(key, value) { await ask('cacheSet', {directory: this.#directory, key, data: toBase64(value)}); }
      async remove(key) { await ask('cacheRemove', {directory: this.#directory, key}); }
    }
    YouTubeJS.Platform.load({...YouTubeJS.Platform.shim, runtime: 'unknown', Cache, eval: (data, env) => Function(...Object.keys(env), data.output)(...Object.values(env))});
    const {Level} = YouTubeJS.Log;
    YouTubeJS.Log.setLevel(Level.ERROR, Level.WARNING, Level.INFO);
    let universal;
    if (cache) {
      __cacheDirectory = cache.cache_dir;
      universal = new YouTubeJS.UniversalCache(cache.persistent, cache.persistent_directory ?? undefined);
    }
    __innertube = await YouTubeJS.Innertube.create({...config, cache: universal, fetch});
    return {session: __session(__innertube.session), constants: {CLIENTS: __serialize(YouTubeJS.Constants.CLIENTS)}};
  },
  // `Player.create`, and the session's from then on: its requests carry the
  // player's signature timestamp. The TV clients' is their own.
  async createPlayer({player_id, variant}) {
    const {session} = __innertube;
    const player = await YouTubeJS.Player.create(session.cache, fetch, session.po_token, player_id, variant);
    session[variant === 'tv' ? 'tv_player' : 'player'] = player;
    return __serialize(player);
  },
  // `Session.getCookieAccount`: whose these cookies are, or null.
  async getCookieAccount({cookie, user_agent}) { return await YouTubeJS.Session.getCookieAccount(cookie, user_agent, fetch) ?? null; },
  async rotateCookies() { return __innertube.session.rotateCookies(); },
  // The session's cookies, with what YouTube replaced since it was created.
  async getCookie() { return __innertube.session.cookie ?? null; },
  async getBasicInfo({video_id, options}) { return __videoInfo(await __innertube.getBasicInfo(video_id, options)); },
  // Of the next response, the player overlay's bar: its chapters.
  async getInfo({target, options}) {
    const info = await __innertube.getInfo(target, options);
    const overlay = info.player_overlays;
    return {...__videoInfo(info),
      player_overlays: overlay ? {type: overlay.type, decorated_player_bar: __serialize(overlay.decorated_player_bar)} : null};
  },
  async search({query, filters}) {
    const search = await __innertube.search(query, filters);
    return {results: __serialize(search.results), estimated_results: search.estimated_results, has_continuation: search.has_continuation};
  },
  async getPlaylist({id}) { return __playlist(await __innertube.getPlaylist(id)); },
  async getChannel({id}) {
    const channel = await __innertube.getChannel(id);
    return {$handle: __retain(channel), metadata: __serialize(channel.metadata),
      tab_urls: (channel.memo.get('Tab') ?? []).map(tab => tab.endpoint?.metadata?.url?.split('/').pop()).filter(Boolean)};
  },
  async getTabByURL({channel, url}) { return __feed(await __live(channel).getTabByURL(url)); },
  async getFeedContinuation({feed}) { return __feed(await __live(feed).getContinuation()); },
  async resolveURL({url}) { return __serialize(await __innertube.resolveURL(url)); },
  async execute({endpoint, args}) {
    const response = await __innertube.actions.execute(endpoint, args);
    return {$handle: __retain(response), success: response.success, status_code: response.status_code};
  },
  // Of the next response, whose the watch page says the playlist is.
  async getWatchPlaylistAuthor({playlist_id}) {
    const {data} = await __innertube.actions.execute('/next', {playlistId: playlist_id});
    const byline = data.contents?.twoColumnWatchNextResults?.playlist?.playlist?.longBylineText;
    return byline ? __serialize(new YouTubeJS.Misc.Author(byline)) : null;
  },
  // How a playlist looks at a glance, from its page on YouTube's mobile website,
  // a sixth of the other's bytes and never parsed: how many videos its header
  // says it has, and the first of them, each with its badge (its length, LIVE)
  // and whether it has a title. Null when the page doesn't say how many: a
  // video added past the first would go unseen.
  async getPlaylistLook({playlist_id}) {
    const {data} = await __innertube.actions.execute('/browse', {browseId: `VL${playlist_id}`, params: 'wgYCCAA=', client: 'MWEB'});
    let count = null;
    const text = (node) => node.content ?? node.simpleText ?? node.runs?.map((run) => run.text).join('');
    (function header(node) {
      if (count !== null || !node || typeof node !== 'object') return;
      const said = Array.isArray(node) ? null : text(node);
      if (typeof said === 'string' && /^(?:[\d,.]+|No) (?:videos?|episodes?)$/.test(said.trim())) count = said.trim();
      else Object.values(node).forEach(header);
    })(data.header);
    if (count === null) return null;
    const videos = [];
    (function list(node) {
      if (!node || typeof node !== 'object') return;
      const {lockupViewModel: lockup, playlistVideoRenderer: video} = node;
      if (lockup) {
        const badges = [];
        (function badge(part) {
          if (!part || typeof part !== 'object') return;
          if (part.thumbnailBadgeViewModel) badges.push(part.thumbnailBadgeViewModel.text);
          else Object.values(part).forEach(badge);
        })(lockup.contentImage);
        videos.push([lockup.contentId, badges.join(), !!lockup.metadata?.lockupMetadataViewModel?.title]);
      } else if (video) {
        videos.push([video.videoId, video.lengthSeconds ?? '', !!video.title]);
      } else {
        Object.values(node).forEach(list);
      }
    })(data.contents);
    return JSON.stringify([count, videos]);
  },
  // `new YT.Playlist(actions, data, already_parsed)`.
  async newPlaylist({data, already_parsed}) {
    return __playlist(new YouTubeJS.YT.Playlist(__innertube.actions, __live(data), already_parsed));
  },
  async getContinuation({playlist}) { return __playlist(await __live(playlist).getContinuation()); },
  async decipher({format, player}) { return __live(format).decipher(player ? __live(player) : undefined); },
  // A caption track's text, as `fmt` (json3, srv3, vtt…), through YouTube.js's
  // fetch, as its getStreamingInfo's text sets are.
  async getCaptionTrack({base_url, fmt}) {
    // The address is signed: its query stays as written, less any format it
    // already names.
    const at = base_url.indexOf('?');
    const query = at < 0 ? [] : base_url.slice(at + 1).split('&').filter((part) => part && !['xosf', 'format', 'fmt'].includes(part.split('=', 1)[0]));
    const url = `${at < 0 ? base_url : base_url.slice(0, at)}?${[...query, `fmt=${fmt}`].join('&')}`;
    const response = await __innertube.session.http.fetch_function(url, {method: 'GET'});
    return {status: response.status, text: response.ok ? await response.text() : ''};
  },
  release(handles) { for (const handle of handles) __handles.delete(handle); },
};
