-- Only the library syncs: the Cloud has forgotten where the listener is in
-- shows they don't follow. Following one sends it.
update episodes set cloud_played_at = null
where cloud_played_at is not null and podcast_id in (select id from podcasts where followed is 0);
