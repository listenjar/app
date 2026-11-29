-- The picture of an episode. What else its feed has it as, in other formats
-- (podcast:alternateEnclosure), as JSON; the file of its picture on this
-- device, which is the sound's file too when one file has both; and whether
-- its download is to have the picture.
alter table episodes add column alternates text;
alter table episodes add column video_path text;
alter table episodes add column download_video integer not null default 0;
update episodes set video_path = download_path where download_path is not null and audio_type like 'video/%';
-- A show's tab in Now Playing: 1 for video, 0 for audio, null for the
-- app's choice.
alter table podcasts add column watch integer;
-- Feeds are read whole again, for their other formats.
update podcasts set etag = null, last_modified = null where kind = 'rss';
