-- How far off published_at may be, in milliseconds: a YouTube listing says
-- only how long ago a video came out, `4d ago` or `2y ago`, rounded down to
-- the day or the year, and its date is put in the middle of that. Null for a
-- date as its feed or the video's own page gives it.
alter table episodes add column published_within integer;
