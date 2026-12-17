-- Database tests for customer discovery. Same setup as tests/growth.sql.
begin;
insert into auth.users(email) values ('owner@t.test'), ('member@t.test');
insert into public.hy_sessions(team_name) values ('Hitchyard'), ('Acme');
insert into public.hy_members(user_id, session_id, name, is_owner)
  select u.id, s.id, case u.email when 'owner@t.test' then 'Matt' else 'Ann' end, u.email = 'owner@t.test'
    from auth.users u join public.hy_sessions s
      on (u.email = 'owner@t.test' and s.team_name = 'Hitchyard') or (u.email = 'member@t.test' and s.team_name = 'Acme');
create function pg_temp.as_user(e text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', (select id::text from auth.users where email = e), false) $$;
create function pg_temp.fails(q text, expect text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return sqlerrm like '%' || expect || '%'; end $$;
create function pg_temp.denied(q text) returns boolean language plpgsql as $$
begin
  execute 'set local role authenticated';
  begin execute q; exception when insufficient_privilege then execute 'reset role'; return true; end;
  execute 'reset role'; return false;
end $$;

select pg_temp.as_user('member@t.test');
do $$ begin
  assert pg_temp.fails($q$select public.hy_discovery()$q$, 'Not allowed'), 'member reads interviews';
  assert pg_temp.fails($q$select public.hy_save_interview('{"who":"X"}')$q$, 'Not allowed'), 'member saves interview';
end $$;

select pg_temp.as_user('owner@t.test');
do $$ declare a bigint; d jsonb; pid bigint; begin
  pid := public.hy_save_prospect('{"name":"Dana Lee","email":"dana@lee.test"}');
  a := public.hy_save_interview(jsonb_build_object('who','Dana Lee','company','Lee Freight','frequency','daily','test_interest','yes',
    'problems', jsonb_build_array('carrier_fall_offs','missing_paperwork'), 'prospect_id', pid, 'follow_up', '2027-01-04',
    'current_solutions','Email and spreadsheets','impact','About 5 hours a week'));
  perform public.hy_save_interview(jsonb_build_object('who','Pat Ray','frequency','monthly','test_interest','maybe',
    'problems', jsonb_build_array('missing_paperwork','detention_disputes')));
  perform public.hy_save_interview(jsonb_build_object('who','Sam Fox','frequency','weekly','problems', jsonb_build_array('missing_paperwork')));
  d := public.hy_discovery();
  assert (d->'summary'->>'interviews')::int = 3 and (d->'summary'->>'want_to_test')::int = 1 and (d->'summary'->>'maybe')::int = 1, 'summary ' || (d->'summary')::text;
  assert d->'problems'->0->>'problem' = 'missing_paperwork' and (d->'problems'->0->>'interviews')::int = 3, 'recurring problem first: ' || (d->'problems')::text;
  assert (d->'problems'->0->>'often')::int = 2, 'daily/weekly count';
  assert pg_temp.fails($q$select public.hy_save_interview('{"who":""}')$q$, 'Enter who'), 'needs a name';
  assert pg_temp.fails($q$select public.hy_save_interview('{"who":"Z","problems":["made_up"]}')$q$, 'check'), 'unknown problem rejected';
  assert pg_temp.fails($q$select public.hy_save_interview('{"who":"Z","test_interest":"definitely"}')$q$, 'check'), 'unknown interest rejected';
  perform public.hy_save_interview(jsonb_build_object('id', a, 'who', 'Dana Lee', 'test_interest', 'no', 'problems', '[]'::jsonb));
  assert (select test_interest from public.hy_interviews where id = a) = 'no', 'edit saved';
  assert (select count(*) from public.hy_interviews where id = a and problems = '{}') = 1, 'problems cleared';
  assert pg_temp.fails($q$select public.hy_save_interview('{"id":99999,"who":"Ghost"}')$q$, 'not found'), 'edit missing';
  perform public.hy_delete_prospect(pid);
  assert (select prospect_id from public.hy_interviews where id = a) is null, 'prospect removal keeps the interview';
  perform public.hy_delete_interview(a);
  assert (select count(*) from public.hy_interviews) = 2, 'delete';
end $$;

do $$ begin
  assert pg_temp.denied($q$select * from public.hy_interviews$q$), 'authenticated reads the table';
end $$;
rollback;
\echo discovery tests passed
