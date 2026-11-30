-- Devices race for a video, whichever asked for it first.
alter table additions drop column fetch_after;
