-- When YouTube was last asked for a video's chapters: some of its answers
-- leave out ones the video has, so none (`[]`) is an answer to ask for again
-- after a while, where chapters stay as they are. Null for an answer from
-- before this was kept, whose `[]` is asked for again at the next play.
alter table youtube_chapters add column asked_at integer;
