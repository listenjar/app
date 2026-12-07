-- 1 where an episode's title is what its video's own page on YouTube says: a
-- listing's no longer replaces it. Listings may give a viewer one of the
-- titles YouTube is testing on some of them; the page, the one the video is
-- known by.
alter table episodes add column page_titled integer not null default 0;

-- A YouTube playlist or channel lists a video it can't play, private, deleted
-- or not out yet, with no title, and such a video came here as an episode
-- named `YouTube video <id>`. Listings skip them now until they have a title,
-- and those already here go, but for one the listener has use of: started,
-- downloaded, in Up Next or loaded, which takes its title once YouTube gives
-- one.
delete from episodes
where podcast_id in (select id from podcasts where kind = 'youtubeFeed')
  and title = 'YouTube video ' || youtube_id
  and position_ms = 0 and download_state = 'none'
  and id not in (select episode_id from queue)
  and id not in (select episode_id from now_playing where episode_id is not null);
