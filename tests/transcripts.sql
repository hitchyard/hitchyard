-- Database tests: call transcripts.
begin;
delete from public.hy_registrations; delete from public.hy_roundtables; delete from public.hy_interviews; delete from public.hy_prospects;
delete from public.hy_members; delete from public.hy_sessions; delete from auth.users;
insert into auth.users(email) values ('owner@t.test'), ('member@t.test');
insert into public.hy_sessions(team_name) values ('Hitchyard'), ('Acme');
insert into public.hy_members(user_id, session_id, name, is_owner)
  select u.id, s.id, 'X', u.email = 'owner@t.test' from auth.users u join public.hy_sessions s
    on (u.email = 'owner@t.test' and s.team_name = 'Hitchyard') or (u.email = 'member@t.test' and s.team_name = 'Acme');
create function pg_temp.as_user(e text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', (select id::text from auth.users where email = e), false) $$;
create function pg_temp.fails(q text, expect text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return sqlerrm like '%' || expect || '%'; end $$;
select pg_temp.as_user('member@t.test');
do $$ begin
  assert pg_temp.fails($q$select public.hy_transcripts_list()$q$, 'Not allowed'), 'member list';
  assert pg_temp.fails($q$select public.hy_save_transcript('{"title":"abc","body":"twenty characters long enough"}')$q$, 'Not allowed'), 'member save';
end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare t bigint; q bigint; l jsonb; begin
  t := public.hy_save_transcript('{"title":"Roundtable 1","held_on":"2027-01-13","body":"Speaker one said the proof of delivery chase takes a lot of calls every week."}');
  l := public.hy_transcripts_list();
  assert jsonb_array_length(l) = 1 and l->0->>'status' = 'new' and (l->0->>'words')::int = 15, 'listed without body';
  assert not (l->0 ? 'body'), 'body never returned to the browser';
  perform public.hy_save_topic('{"title":"POD chase","kind":"problem"}');
  q := (select max(id) from public.hy_topics);
  update public.hy_topics set transcript_id = t where id = q;
  perform public.hy_topic_heard(q); perform public.hy_topic_heard(q);
  assert (select mentions from public.hy_topics where id = q) = 3, 'heard twice more';
  assert (public.hy_transcripts_list()->0->>'entries')::int = 1, 'entry count';
  perform public.hy_set_transcript(t, 'processed');
  assert (select processed_at is not null from public.hy_transcripts where id = t), 'processed';
  assert pg_temp.fails($q$select public.hy_save_transcript('{"title":"abc","body":"short"}')$q$, 'check'), 'too short';
  perform public.hy_delete_transcript(t);
  assert (select transcript_id is null from public.hy_topics where id = q), 'link cleared, entry kept';
end $$;
rollback;
\echo transcripts tests passed
