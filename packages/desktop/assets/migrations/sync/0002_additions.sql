-- Videos the listener added to a podcast of their own on this device, which
-- uploads them, until they are in the podcast's feed. fetch_after is when it
-- may start, when another device asked for the video first.
create table additions (
  feed_id text not null,
  episode_id text not null,
  source_url text not null,
  title text not null,
  duration_seconds integer,
  fetch_after integer,
  primary key (feed_id, episode_id)
) strict, without rowid;
