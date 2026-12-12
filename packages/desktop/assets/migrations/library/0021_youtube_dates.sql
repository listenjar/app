-- Whether a followed YouTube channel or playlist has been scanned whole since
-- listings began carrying when each video came out (0018_rough_dates.sql).
-- Shows followed before then, whose back catalogue had no dates, scan whole
-- once on their next refresh instead of only their newest page, and flip to 1
-- so a video gone from YouTube never triggers full scans forever.
alter table podcasts add column dated integer not null default 0;

-- Share any already-known video dates across non-own shows (e.g. a video whose
-- own page was opened or that played elsewhere).
update episodes set (published_at, published_within) = (
  select s.published_at, s.published_within from episodes s
  join podcasts sp on sp.id is s.podcast_id
  where s.source_url is not null and s.source_url is episodes.source_url
    and s.published_at is not null and sp.kind is not 'own'
  order by coalesce(s.published_within, 0), s.id limit 1
)
where source_url is not null
  and podcast_id not in (select id from podcasts where kind is 'own')
  and exists (
    select 1 from episodes s
    join podcasts sp on sp.id is s.podcast_id
    where s.source_url is not null and s.source_url is episodes.source_url
      and s.published_at is not null and sp.kind is not 'own'
      and (episodes.published_at is null or episodes.published_within > coalesce(s.published_within, 0))
  );

update podcasts set dated = 1
where kind is not 'youtubeFeed'
   or refreshed_at is not null and not exists (
     select 1 from episodes e where e.podcast_id is podcasts.id and e.published_at is null
   );
