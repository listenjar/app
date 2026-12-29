-- Downloads, and the uploads after them, that iOS goes on with while the app
-- is suspended or isn't running (system_transfers.dart), with all it takes to
-- finish each without asking YouTube again.
create table handoffs (
  key text primary key references downloads (key) on delete cascade,
  episode_id text not null,
  title text not null,
  content_type text not null,
  -- The stream's address on YouTube's media servers, and whom it's for.
  url text not null,
  user_agent text not null,
  total integer not null,
  validator text,
  chapters text not null,
  -- 1 once the file to upload is made.
  ready integer not null default 0,
  -- Where it goes (PresignedUpload), once the API said.
  upload text
) strict, without rowid;
