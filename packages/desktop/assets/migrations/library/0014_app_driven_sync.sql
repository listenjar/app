-- The app brings the library and the listener's account in step when it has
-- reason to (backend_sync.dart). What plays and Up Next are each device's own
-- from here on, so the base they were merged from goes; the next sync starts
-- over, and the newest play of each episode wins.
drop table sync_base;
delete from settings where key in ('sync_user', 'sync_version');

-- The episode's played_at when the Cloud last had it: one that differs was
-- played here since, and is to be sent.
alter table episodes add column cloud_played_at integer;
create index episodes_unsent on episodes (podcast_id)
  where played_at is not null and cloud_played_at is not played_at;

-- The RSS shows the Cloud has, followed or removed since. `waiting` marks
-- what it says that isn't so here yet; else a show that differs from it was
-- followed or let go here since, and is to be sent.
create table cloud_follows (
  url text primary key,
  changed_at integer not null,
  removed integer not null,
  waiting integer not null
) strict, without rowid;

-- Places the Cloud has for episodes that can't take them yet: their show
-- doesn't list them here, or they are loaded in the player.
create table cloud_episodes (
  show text not null,
  guid text not null,
  position_ms integer not null,
  played integer not null,
  played_at integer not null,
  primary key (show, guid)
) strict, without rowid;

-- When a show's episodes last changed, as a refresh found; refreshed_at is
-- when it last looked, changed or not.
alter table podcasts add column changed_at integer;
