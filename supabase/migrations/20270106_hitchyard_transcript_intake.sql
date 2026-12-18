-- Transcripts that arrive by themselves (from the call recorder) instead of being pasted.
alter table public.hy_transcripts add column external_id text, add column source text not null default 'pasted' check (source in ('pasted','recorder'));
create unique index hy_transcripts_external on public.hy_transcripts (venture, external_id) where external_id is not null;

-- Service only. Repeats of the same call are ignored. The call is linked to the roundtable held within a day of it.
create function public.hy_transcript_ingest(p_external text, p_title text, p_held_on date, p_body text) returns text
language plpgsql security definer set search_path = '' as $$
declare rid bigint; d date := coalesce(p_held_on, current_date);
begin
  if char_length(trim(coalesce(p_body,''))) < 20 then return 'too short'; end if;
  if p_external is not null and exists (select 1 from public.hy_transcripts where venture = 'freight' and external_id = p_external) then return 'duplicate'; end if;
  select r.id into rid from public.hy_roundtables r
   where r.venture = 'freight' and r.status <> 'cancelled' and abs((r.starts_at at time zone 'America/Denver')::date - d) <= 1
   order by abs((r.starts_at at time zone 'America/Denver')::date - d), r.id limit 1;
  insert into public.hy_transcripts(title, held_on, roundtable_id, body, external_id, source)
  values (left(trim(coalesce(nullif(p_title,''), 'Recorded call')), 140), d, rid, left(trim(p_body), 200000), p_external, 'recorder');
  return 'saved';
end $$;
revoke execute on function public.hy_transcript_ingest(text, text, date, text) from public, anon, authenticated;
grant execute on function public.hy_transcript_ingest(text, text, date, text) to service_role;
