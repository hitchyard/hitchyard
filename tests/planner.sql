-- Database tests: opportunity queue and weekly planner.
begin;
delete from public.hy_registrations; delete from public.hy_roundtables; delete from public.hy_interviews; delete from public.hy_prospects;
delete from public.hy_members; delete from public.hy_sessions; delete from auth.users; delete from public.hy_week_plan;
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
  assert pg_temp.fails($q$select public.hy_plan()$q$, 'Not allowed'), 'member plan';
  assert pg_temp.fails($q$select public.hy_save_plan('{}')$q$, 'Not allowed'), 'member save';
  assert pg_temp.fails($q$select public.hy_reset_weekly()$q$, 'Not allowed'), 'member reset';
end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare id1 bigint; pl jsonb; begin
  perform public.hy_save_topic('{"title":"Brokers keep losing PODs","kind":"problem","impact":"weekly","workaround":"email chase","next_action":"ask 3 more"}');
  id1 := (select max(id) from public.hy_topics);
  assert (select kind from public.hy_topics where id = id1) = 'problem', 'kind';
  perform public.hy_save_topic(jsonb_build_object('id', id1, 'status', 'validating', 'next_action', 'call two brokers'));
  assert (select status || next_action from public.hy_topics where id = id1) = 'validatingcall two brokers', 'edit';
  assert pg_temp.fails($q$select public.hy_save_topic('{"title":"x y z","kind":"nope"}')$q$, 'Unknown type'), 'bad kind';
  perform public.hy_save_plan('{"goal":"Ten roundtable registrations","ingredients":["a","b"],"bottleneck":"time","target_date":"2027-01-08","daily":{"mon":"post"},"result":"","review":[true,false]}');
  pl := public.hy_plan();
  assert pl->'current'->>'goal' = 'Ten roundtable registrations', 'goal saved';
  assert jsonb_array_length(pl->'current'->'ingredients') = 3, 'three ingredients';
  perform public.hy_save_plan('{"goal":"Changed"}');
  assert (select count(*) from public.hy_week_plan) = 1, 'upsert one row';
  -- last week becomes "previous"; carry-forward copies the goal but not the days
  update public.hy_week_plan set week_start = week_start - 7;
  perform public.hy_save_plan('{"goal":"","daily":{"mon":"x"}}');
  perform public.hy_carry_forward();
  pl := public.hy_plan();
  assert pl->'previous'->>'goal' = 'Changed', 'previous';
  assert pl->'current'->>'goal' = 'Changed', 'carried goal';
  assert pl->'current'->'daily' = '{"mon":"x"}'::jsonb, 'daily kept on carry';
  perform public.hy_set_weekly('find', true); perform public.hy_reset_weekly();
  assert public.hy_weekly() = '[]'::jsonb, 'reset';
end $$;
rollback;
\echo planner tests passed
