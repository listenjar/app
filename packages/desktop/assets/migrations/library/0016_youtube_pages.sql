-- Whose a YouTube video is, and whether it can play yet: 'live' for a stream
-- going on, 'upcoming' for one still to come, which starts_at says the start
-- of once its page did. Null for one that plays.
alter table episodes add column channel_id text;
alter table episodes add column channel text;
alter table episodes add column live text;
alter table episodes add column starts_at integer;

-- Whose a YouTube playlist is, and the tabs YouTube says a channel has, with
-- spaces between (links.dart's ChannelTab); null until it's asked.
alter table podcasts add column channel_id text;
alter table podcasts add column tabs text;

-- Where the listener is in a YouTube video, and whether they played it, is one
-- for all the shows that have it: the library (library.dart's _share) keeps
-- them the same from here on. Whichever was played last is right. One marked
-- played only because it was older than its show's follow (played_at is null)
-- says nothing.
create index episodes_by_source on episodes (source_url) where source_url is not null;

update episodes set (position_ms, played, played_at) = (
  select s.position_ms, s.played, s.played_at from episodes s
  where s.source_url = episodes.source_url and s.played_at is not null
  order by s.played_at desc, s.id limit 1
)
where source_url is not null and exists (
  select 1 from episodes s
  where s.source_url = episodes.source_url and s.played_at > coalesce(episodes.played_at, 0)
);
