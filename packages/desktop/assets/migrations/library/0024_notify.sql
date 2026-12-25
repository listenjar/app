-- Whether the system tells the listener of a show's new episodes: off until
-- they turn it on for that show (notifications.dart).
alter table podcasts add column notify integer not null default 0;
