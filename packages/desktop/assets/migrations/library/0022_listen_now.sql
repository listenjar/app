-- Listen Now's Continue listening holds one card per show the listener is
-- in the middle of.
--
-- The order the listener last played a show in from its page: 1 from its
-- first (or oldest) episode, 0 from its newest; null until they do, and then
-- a serial show goes from its first. A show played from its first keeps its
-- card with the next part, and plays on into it, wherever a part was started.
alter table podcasts add column oldest_first integer;
-- When the listener removed the show from Continue listening; its card is
-- back once they play any of it again.
alter table podcasts add column continue_removed_at integer;
