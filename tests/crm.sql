-- Database tests: CRM fields, history, roundtable registration, attendance, feedback, dashboard.
begin;
delete from public.hy_interviews; delete from public.hy_prospects; delete from public.hy_members; delete from public.hy_sessions; delete from auth.users;
insert into auth.users(email) values ('owner@t.test'), ('member@t.test');
insert into public.hy_sessions(team_name) values ('Hitchyard'), ('Acme');
insert into public.hy_members(user_id, session_id, name, is_owner)
  select u.id, s.id, 'X', u.email = 'owner@t.test' from auth.users u join public.hy_sessions s
    on (u.email = 'owner@t.test' and s.team_name = 'Hitchyard') or (u.email = 'member@t.test' and s.team_name = 'Acme');
create function pg_temp.as_user(e text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', (select id::text from auth.users where email = e), false) $$;
create function pg_temp.fails(q text, expect text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return sqlerrm like '%' || expect || '%'; end $$;

-- Public registration with no roundtable scheduled still applies and records a prospect.
do $$ declare r jsonb; begin
  r := public.hy_register_roundtable('Ann Ray', 'ann@x.test', 'X Freight', 'Owner', 'Carrier fall-offs');
  assert (r->>'registered')::boolean = false and (r->>'new_application')::boolean, 'applied, nothing to register for: ' || r::text;
  assert (select count(*) from public.hy_prospects where lower(email) = 'ann@x.test' and application_id is not null) = 1, 'prospect linked to application';
  assert (select count(*) from public.hy_activity a join public.hy_prospects p on p.id = a.prospect_id where p.email = 'ann@x.test' and a.kind = 'application') = 1, 'history shows application';
end $$;

select pg_temp.as_user('member@t.test');
do $$ begin
  assert pg_temp.fails($q$select public.hy_dashboard()$q$, 'Not allowed'), 'member sees dashboard';
  assert pg_temp.fails($q$select public.hy_save_roundtable('{"title":"X","starts_at":"2027-01-01T10:00:00Z"}')$q$, 'Not allowed'), 'member saves roundtable';
  assert pg_temp.fails($q$select public.hy_prospect_history(1)$q$, 'Not allowed'), 'member reads history';
end $$;

select pg_temp.as_user('owner@t.test');
do $$ declare rt bigint; r jsonb; pid bigint; reg bigint; tok uuid; d jsonb; post bigint; begin
  rt := public.hy_save_roundtable(jsonb_build_object('title', 'Freight Ops Roundtable', 'starts_at', (now() + interval '20 hours')::text, 'link', 'https://meet.test/x'));
  r := public.hy_register_roundtable('Ann Ray', 'ANN@x.test', 'X Freight', 'Owner', 'Carrier fall-offs');
  assert (r->>'registered')::boolean and not (r->>'already')::boolean, 'registered ' || r::text;
  assert r->'roundtable'->>'title' = 'Freight Ops Roundtable', 'roundtable details returned';
  tok := (r->>'token')::uuid;
  assert (select community_status from public.hy_prospects where lower(email) = 'ann@x.test') = 'registered', 'prospect marked registered';
  r := public.hy_register_roundtable('Ann Ray', 'ann@x.test', 'X Freight', 'Owner', 'Carrier fall-offs');
  assert (r->>'already')::boolean and (select count(*) from public.hy_registrations) = 1, 'no duplicate registration';
  assert (r->>'token')::uuid = tok, 'same token';
  -- bots fill the hidden field and get nothing recorded
  perform public.hy_register_roundtable('Bot', 'bot@x.test', 'B', 'B', 'Other', 'http://spam');
  assert (select count(*) from public.hy_prospects where lower(email) = 'bot@x.test') = 0, 'honeypot';
  -- reminder is due (starts within 26 hours), then not again once marked
  d := public.hy_roundtable_mail_due();
  assert jsonb_array_length(d->'reminders') = 1, 'one reminder due: ' || d::text;
  reg := public.hy_registration_id(tok);
  perform public.hy_registration_mark(array[reg], 'reminder');
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'reminders') = 0, 'reminder sent once';
  -- attendance
  perform public.hy_set_registration(reg, 'confirmed');
  assert (select community_status from public.hy_prospects where lower(email) = 'ann@x.test') = 'confirmed', 'confirmed';
  perform public.hy_set_registration(reg, 'attended');
  assert (select community_status from public.hy_prospects where lower(email) = 'ann@x.test') = 'attended', 'attended';
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'followups') = 0, 'no follow-up before the meeting is marked done';
  perform public.hy_save_roundtable(jsonb_build_object('id', rt, 'title', 'Freight Ops Roundtable', 'starts_at', (now() + interval '20 hours')::text, 'status', 'done'));
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'followups') = 1, 'follow-up due after meeting';
  perform public.hy_registration_mark(array[reg], 'followup');
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'followups') = 0, 'follow-up once';
  -- feedback by token only
  assert public.hy_submit_feedback(tok, 5, 'Useful'), 'feedback saved';
  assert not public.hy_submit_feedback(gen_random_uuid(), 5, 'x'), 'unknown token saves nothing';
  assert pg_temp.fails($q$select public.hy_submit_feedback(gen_random_uuid(), 9, '')$q$, 'rating'), 'rating range';
  -- CRM fields and history
  pid := public.hy_save_prospect('{"name":"Cy Lo","industry":"Freight brokerage","business_size":"2-5","priority":1,"product_interest":"maybe"}');
  assert (select business_size from public.hy_prospects where id = pid) = '2-5', 'size saved';
  perform public.hy_save_prospect(jsonb_build_object('id', pid, 'name', 'Cy Lo', 'status', 'invited'));
  assert (select industry from public.hy_prospects where id = pid) = 'Freight brokerage', 'omitted fields are kept';
  perform public.hy_log_activity(pid, 'call', 'Talked about detention');
  assert (select last_contact from public.hy_prospects where id = pid) = current_date, 'call updates last contact';
  assert jsonb_array_length(public.hy_prospect_history(pid)) = 3, 'history: created, status, call: ' || public.hy_prospect_history(pid)::text;
  assert pg_temp.fails($q$select public.hy_log_activity(1, 'status', 'x')$q$, 'Choose note'), 'cannot fake a status line';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":"Z","business_size":"huge"}')$q$, 'check'), 'bad size rejected';
  -- interview links to prospect
  perform public.hy_save_interview(jsonb_build_object('who', 'Cy Lo', 'prospect_id', pid, 'test_interest', 'yes', 'problems', '["missing_paperwork"]'::jsonb));
  assert (select discovery_status from public.hy_prospects where id = pid) = 'completed', 'discovery completed';
  assert (select product_interest from public.hy_prospects where id = pid) = 'yes', 'interest from interview';
  -- engagement and dashboard
  insert into public.hy_posts(body, status, published_at) values ('Hello', 'published', now()) returning id into post;
  perform public.hy_post_engagement(post, 900, 12, 3, 2);
  assert pg_temp.fails($q$select public.hy_post_engagement(99999, 1, 1, 1, 1)$q$, 'Only published'), 'engagement needs a published post';
  d := public.hy_dashboard();
  assert (d->>'prospects')::int = 2 and (d->>'registrations')::int = 1 and (d->>'attended')::int = 1 and (d->>'interviews')::int = 1
     and (d->>'testing')::int = 1 and (d->>'published')::int = 1 and (d->>'engagement')::int = 17 and (d->>'impressions')::int = 900
     and (d->>'feedback')::numeric = 5.0, 'dashboard ' || d::text;
  assert jsonb_array_length((select public.hy_roundtables()->0->'registrations')) = 1, 'owner list shows registrations';
end $$;

do $$ begin
  set local role anon;
  begin perform public.hy_dashboard(); assert false, 'anon read dashboard'; exception when insufficient_privilege then null; end;
  begin perform public.hy_roundtable_mail_due(); assert false, 'anon read mail list'; exception when insufficient_privilege then null; end;
  reset role;
end $$;
rollback;
\echo crm tests passed
