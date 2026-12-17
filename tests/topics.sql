-- Database tests: topic queue and weekly routine.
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
  assert pg_temp.fails($q$select public.hy_topics_list()$q$, 'Not allowed'), 'member lists';
  assert pg_temp.fails($q$select public.hy_set_weekly('find', true)$q$, 'Not allowed'), 'member weekly';
end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare n int; id1 bigint; begin
  n := jsonb_array_length(public.hy_topics_list());
  perform public.hy_save_topic('{"title":"New topic","angle":"x"}');
  assert jsonb_array_length(public.hy_topics_list()) = n + 1, 'topic added';
  id1 := (select max(id) from public.hy_topics);
  perform public.hy_save_topic(jsonb_build_object('id', id1, 'status', 'used'));
  assert (select status from public.hy_topics where id = id1) = 'used', 'status';
  perform public.hy_delete_topic(id1);
  assert jsonb_array_length(public.hy_topics_list()) = n, 'deleted';
  perform public.hy_set_weekly('find', true); perform public.hy_set_weekly('share', true);
  assert jsonb_array_length(public.hy_weekly()) = 2, 'two done';
  perform public.hy_set_weekly('find', false);
  assert public.hy_weekly() = '["share"]'::jsonb, 'unchecked';
  assert pg_temp.fails($q$select public.hy_set_weekly('x', true)$q$, 'Unknown step'), 'bad step';
end $$;
rollback;
\echo topics tests passed
