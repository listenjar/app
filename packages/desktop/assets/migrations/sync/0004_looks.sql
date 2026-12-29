-- What a feed's show and its RSS looked like when the whole show was last gone
-- through and had nothing to bring up. While they still look the same, it
-- isn't gone through again (sync.dart).
create table looks (
  feed_id text primary key,
  seen text not null,
  at integer not null
) strict, without rowid;
