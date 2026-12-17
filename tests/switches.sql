-- Database tests: automation switches.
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
do $$ begin assert pg_temp.fails($q$select public.hy_set_automation('reminder', false)$q$, 'Not allowed'), 'member flips switch'; end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare rt bigint; r jsonb; reg bigint; begin
  assert (public.hy_automation()->>'reminder')::boolean, 'on by default';
  rt := public.hy_save_roundtable(jsonb_build_object('title', 'RT', 'starts_at', (now() + interval '20 hours')::text));
  r := public.hy_register_roundtable('Ann', 'ann@x.test', 'X', 'Owner', 'Other');
  assert (r->>'confirm')::boolean, 'confirm flag on';
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'reminders') = 1, 'reminder due';
  perform public.hy_set_automation('reminder', false);
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'reminders') = 0, 'reminder off';
  perform public.hy_set_automation('reminder', true);
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'reminders') = 1, 'reminder back on';
  perform public.hy_set_automation('confirmation', false);
  r := public.hy_register_roundtable('Bo', 'bo@x.test', 'X', 'Owner', 'Other');
  assert not (r->>'confirm')::boolean, 'confirm flag off';
  perform public.hy_set_automation('digest', false);
  update public.hy_prospects set follow_up = current_date - 1;
  assert jsonb_array_length(public.hy_followups_due()) = 0, 'digest off';
  perform public.hy_set_automation('digest', true);
  assert jsonb_array_length(public.hy_followups_due()) >= 1, 'digest on';
  assert pg_temp.fails($q$select public.hy_set_automation('nope', true)$q$, 'Unknown switch'), 'unknown key';
end $$;
rollback;
\echo switches tests passed
