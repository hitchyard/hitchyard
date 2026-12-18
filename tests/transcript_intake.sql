-- Database tests: transcripts that arrive from the call recorder.
begin;
delete from public.hy_topics; delete from public.hy_transcripts; delete from public.hy_registrations; delete from public.hy_roundtables;
insert into public.hy_roundtables(title, starts_at) values ('Freight Ops Roundtable', '2027-01-13 18:00:00+00'), ('Later', '2027-02-24 18:00:00+00');
do $$ declare t public.hy_transcripts; begin
  assert public.hy_transcript_ingest('r1', 'Call', '2027-01-13', 'Matt: welcome everyone to the roundtable') = 'saved', 'saved';
  assert public.hy_transcript_ingest('r1', 'Call', '2027-01-13', 'Matt: welcome everyone to the roundtable') = 'duplicate', 'repeat ignored';
  assert public.hy_transcript_ingest('r2', 'Call', '2027-01-13', 'short') = 'too short', 'short refused';
  select * into t from public.hy_transcripts where external_id = 'r1';
  assert t.source = 'recorder' and t.status = 'new', 'recorder, new';
  assert t.roundtable_id = (select id from public.hy_roundtables where title = 'Freight Ops Roundtable'), 'linked to the roundtable that day';
  assert public.hy_transcript_ingest('r3', '', '2027-05-01', 'Matt: an unrelated call with nobody') = 'saved', 'saved without roundtable';
  assert (select roundtable_id from public.hy_transcripts where external_id = 'r3') is null, 'no roundtable nearby';
  assert (select title from public.hy_transcripts where external_id = 'r3') = 'Recorded call', 'default title';
end $$;
rollback;
select 'transcript intake tests passed';
