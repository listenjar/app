-- An episode's transcripts as its feed lists them (`podcast:transcript`), a
-- JSON list of their url, type, language and rel; null for none. What they
-- say is kept apart, in `transcripts/` beside the library, once fetched.
alter table episodes add column transcripts text;
