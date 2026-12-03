-- Following and the Cloud are apart: a YouTube playlist or channel, or a
-- podcast of the listener's own, stays the show it is here whether or not it
-- is in their Cloud, and plays what Listenjar stores of it first. Those that
-- became the RSS show Listenjar hosts of them (kind 'rss' with a
-- cloud_feed_id) are the YouTube shows they were again: the RSS's <link> is
-- the playlist or channel (apps/backend/src/rss.ts), and each episode's is its
-- video. A podcast of the listener's own keeps its Listenjar feed, the same
-- one on the server, which has its videos on every device now.

-- When a podcast of the listener's own's Listenjar feed was seen to have the
-- video: null while it is this device's alone (cloud_shows.dart).
alter table episodes add column feed_at integer;

update episodes set
  guid = 'yt:' || substr(link, 33), youtube_id = substr(link, 33), source_url = link,
  audio_url = null, audio_type = null, audio_bytes = null, alternates = null,
  feed_at = case when (
    select p.link from podcasts p where p.id = episodes.podcast_id
  ) like 'https://www.youtube.com/%' then null else unixepoch() * 1000 end
where podcast_id in (select id from podcasts where kind = 'rss' and cloud_feed_id is not null)
  and link like 'https://www.youtube.com/watch?v=___________';

delete from episodes
where podcast_id in (select id from podcasts where kind = 'rss' and cloud_feed_id is not null)
  and youtube_id is null;

-- One of a playlist or channel followed here already, as it is, gives way.
delete from podcasts
where kind = 'youtubeFeed' and feed_url in (
  select link from podcasts where kind = 'rss' and cloud_feed_id is not null
);

update podcasts set
  kind = 'youtubeFeed', feed_url = link, cloud_feed_id = null,
  etag = null, last_modified = null, refresh_error = null
where kind = 'rss' and cloud_feed_id is not null
  and (link like 'https://www.youtube.com/playlist?list=%' or link like 'https://www.youtube.com/channel/UC%');

update podcasts set
  kind = 'own', feed_url = 'listenjar:own:' || cloud_feed_id, link = null, author = 'Podcast of your own',
  etag = null, last_modified = null, refresh_error = null
where kind = 'rss' and cloud_feed_id is not null;

-- The library on the server is keyed afresh (YouTube shows by their source,
-- videos by their id): this device merges with it again, from the start.
delete from settings where key in ('sync_user', 'sync_version');
