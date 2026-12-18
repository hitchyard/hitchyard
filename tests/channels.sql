-- Database tests: six-strategy list, tracking links, report, follow-ups.
begin;
delete from public.hy_channels; delete from public.hy_network_applications; delete from public.hy_settings;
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
do $$ declare l jsonb; r jsonb; i bigint; begin
  perform pg_temp.as_user('member@t.test');
  assert pg_temp.fails($q$select public.hy_channels_list()$q$, 'Not allowed'), 'member blocked';
  assert pg_temp.fails($q$select public.hy_channel_save('{"strategy":"ads","name":"x1"}')$q$, 'Not allowed'), 'member cannot save';
  perform pg_temp.as_user('owner@t.test');
  assert pg_temp.fails($q$select public.hy_channel_save('{"strategy":"ads","name":"Bad strategy"}')$q$, 'check'), 'strategy checked';
  perform public.hy_channel_save('{"strategy":"speaking","name":"Freight 360 podcast","url":"https://x.test","follow_up":"2020-01-01","cost":"0"}');
  perform public.hy_channel_save('{"strategy":"advertising","name":"Think Freight newsletter","cost":"150.50","status":"booked"}');
  l := public.hy_channels_list();
  assert jsonb_array_length(l) = 2, 'two items';
  i := (select (x->>'id')::bigint from jsonb_array_elements(l) x where x->>'strategy' = 'speaking');
  assert (select x->>'ref' from jsonb_array_elements(l) x where x->>'strategy' = 'speaking') = 'sp-' || i, 'ref code made';
  -- sign-ups through the link are credited
  insert into public.hy_network_applications(name, email, company, role, challenge, details) values
    ('A','a@x.test','C','Owner','Missing proof of delivery','Came from: sp-' || i),
    ('B','b@x.test','C','Owner','Missing proof of delivery','Came from: sp-' || i || '9'),
    ('C','c@x.test','C','Owner','Missing proof of delivery','Came from: dm'),
    ('D','d@x.test','C','Owner','Missing proof of delivery','');
  r := public.hy_strategy_report();
  assert jsonb_array_length(r) = 6, 'six strategies';
  assert (select (x->>'signups')::int from jsonb_array_elements(r) x where x->>'strategy' = 'speaking') = 1, 'exact link match only';
  assert (select (x->>'signups')::int from jsonb_array_elements(r) x where x->>'strategy' = 'direct') = 1, 'built-in dm link counts as direct';
  assert (select (x->>'due')::int from jsonb_array_elements(r) x where x->>'strategy' = 'speaking') = 1, 'overdue counted';
  assert (select (x->>'cost')::numeric from jsonb_array_elements(r) x where x->>'strategy' = 'advertising') = 150.50, 'cost summed';
  assert (select (x->>'done')::int from jsonb_array_elements(r) x where x->>'strategy' = 'advertising') = 1, 'booked counted';
  -- update keeps the code and clears a date
  perform public.hy_channel_save(jsonb_build_object('id', i, 'name', 'Freight 360', 'status', 'contacted', 'follow_up', ''));
  assert (select ref from public.hy_channels where id = i) = 'sp-' || i, 'code kept';
  assert (select follow_up from public.hy_channels where id = i) is null, 'follow-up cleared';
  assert (select status from public.hy_channels where id = i) = 'contacted', 'status saved';
  -- follow-up list
  perform public.hy_channel_save(jsonb_build_object('id', i, 'follow_up', '2020-01-02', 'next_action', 'Send the guest pitch'));
  insert into public.hy_settings(key, enabled) values ('digest', true);
  assert (select count(*) from jsonb_array_elements(public.hy_followups_due()) x where x->>'kind' = 'channel') = 1, 'channel follow-up listed';
  perform public.hy_channel_delete(i);
  assert jsonb_array_length(public.hy_channels_list()) = 1, 'deleted';
end $$;
rollback;
select 'channels tests passed';
