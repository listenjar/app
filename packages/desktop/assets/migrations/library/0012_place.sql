-- A YouTube playlist's or channel's videos come with no date, only a place
-- in its listing: from 0, a playlist's first or a channel's newest. Videos a
-- refresh finds later have none, as they are dated, and newer than these.
-- Rows before this have none either, and go by their id as they did.
alter table episodes add column place integer;
