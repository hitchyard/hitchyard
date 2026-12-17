-- Database tests for the Growth tools (prospects, post queue, LinkedIn publishing state).
-- Same setup as tests/billing.sql: psql -v ON_ERROR_STOP=1 -f tests/growth.sql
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
begin execute q; return false;
exception when others then return sqlerrm like '%' || expect || '%'; end $$;
create function pg_temp.svc(q text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  execute 'set local role service_role';
  begin execute 'select to_jsonb(' || q || ')' into r; exception when others then execute 'reset role'; raise; end;
  execute 'reset role'; return r;
end $$;
create function pg_temp.denied(q text) returns boolean language plpgsql as $$
begin
  execute 'set local role authenticated';
  begin execute q; exception when insufficient_privilege then execute 'reset role'; return true; end;
  execute 'reset role'; return false;
end $$;

-- 1. Only the owner can use any of it.
select pg_temp.as_user('member@t.test');
do $$ begin
  assert pg_temp.fails($q$select public.hy_growth()$q$, 'Not allowed'), 'member sees growth';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":"X"}')$q$, 'Not allowed'), 'member saves prospect';
  assert pg_temp.fails($q$select public.hy_save_post(null,'education','hello')$q$, 'Not allowed'), 'member saves post';
  assert pg_temp.fails($q$select public.hy_post_action(1,'approve')$q$, 'Not allowed'), 'member approves';
end $$;

-- 2. Prospects: add, validate, duplicates, edit, import, delete.
select pg_temp.as_user('owner@t.test');
do $$ declare i bigint; r jsonb; begin
  i := public.hy_save_prospect('{"name":"Dana Lee","company":"Lee Freight","email":"Dana@Lee.test","linkedin_url":"https://www.linkedin.com/in/dana"}');
  assert i is not null, 'no id';
  assert (select email from public.hy_prospects where id = i) = 'dana@lee.test', 'email not lower-cased';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":"Dana Again","email":"dana@lee.test"}')$q$, 'already on the list'), 'duplicate email';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":"Bad","email":"nope"}')$q$, 'email'), 'bad email';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":"Bad","linkedin_url":"https://evil.test/in/x"}')$q$, 'LinkedIn link'), 'bad link';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"name":""}')$q$, 'Enter a name'), 'no name';
  perform public.hy_save_prospect(jsonb_build_object('id', i, 'name', 'Dana Lee', 'status', 'invited', 'follow_up', '2027-01-05', 'notes', 'Sent invite'));
  assert (select status from public.hy_prospects where id = i) = 'invited', 'status not saved';
  assert (select follow_up from public.hy_prospects where id = i) = date '2027-01-05', 'follow up not saved';
  r := public.hy_import_prospects('[{"name":"A One","email":"a@one.test"},{"name":"A One","email":"a@one.test"},{"name":""},{"name":"B Two","linkedin_url":"https://www.linkedin.com/in/btwo"}]');
  assert (r->>'added')::int = 2 and (r->>'skipped')::int = 2, 'import counts ' || r::text;
  assert (select source from public.hy_prospects where email = 'a@one.test') = 'csv', 'csv source';
  assert pg_temp.fails($q$select public.hy_save_prospect('{"id":99999,"name":"Ghost"}')$q$, 'not found'), 'edit missing';
  perform public.hy_delete_prospect((select id from public.hy_prospects where name = 'B Two'));
  assert (select count(*) from public.hy_prospects) = 2, 'delete';
end $$;

-- 3. Post queue: draft -> approve -> schedule; edits send it back to draft; reject; manual publish.
do $$ declare p bigint; q bigint; g jsonb; begin
  p := public.hy_save_post(null, 'education', 'Missing POD checklist: call the driver first.');
  assert (select status from public.hy_posts where id = p) = 'draft', 'new post is a draft';
  assert pg_temp.fails($q$select public.hy_save_post(null,'education','   ')$q$, '1 to 3,000'), 'empty post';
  perform public.hy_post_action(p, 'approve', now() + interval '1 day');
  assert (select status from public.hy_posts where id = p) = 'approved', 'approved';
  assert (select approved_by from public.hy_posts where id = p) = 'Matt', 'approver recorded';
  assert pg_temp.fails(format('select public.hy_post_action(%s,''approve'')', p), 'Only a draft'), 'double approve';
  perform public.hy_save_post(p, 'education', 'Missing POD checklist: call the driver first, then the receiver.');
  assert (select status from public.hy_posts where id = p) = 'draft', 'edit reopens the draft';
  assert (select scheduled_at from public.hy_posts where id = p) is null, 'edit clears the schedule';
  perform public.hy_post_action(p, 'approve');
  perform public.hy_post_action(p, 'schedule', now() + interval '2 days');
  assert (select scheduled_at from public.hy_posts where id = p) > now() + interval '1 day', 'scheduled';
  perform public.hy_post_action(p, 'unapprove');
  assert (select status from public.hy_posts where id = p) = 'draft', 'unapproved';
  q := public.hy_save_post(null, 'poll', 'Which hurts most?');
  perform public.hy_post_action(q, 'reject');
  assert (select status from public.hy_posts where id = q) = 'rejected', 'rejected';
  assert pg_temp.fails(format('select public.hy_post_action(%s,''approve'')', q), 'Only a draft'), 'rejected cannot be approved';
  assert pg_temp.fails(format('select public.hy_post_action(%s,''mark_published'',null,''https://evil.test/x'')', p), 'linkedin.com'), 'bad post link';
  perform public.hy_post_action(p, 'mark_published', null, 'https://www.linkedin.com/feed/update/urn:li:share:1');
  assert (select status || '/' || method from public.hy_posts where id = p) = 'published/manual', 'manual publish';
  assert pg_temp.fails(format('select public.hy_save_post(%s,''education'',''edit after publish'')', p), 'no longer be edited'), 'published is locked';
  g := public.hy_growth();
  assert (g->'summary'->>'published')::int = 1 and (g->'summary'->>'prospects')::int = 2, 'summary ' || (g->'summary')::text;
  assert (g->'linkedin'->>'connected')::boolean = false, 'not connected yet';
end $$;

-- 4. Publishing: only approved, due posts are claimed, once; retries back off; final failure stops.
do $$ declare p bigint; c jsonb; r text; begin
  p := public.hy_save_post(null, 'announcement', 'Roundtable on Thursday.');
  reset role;
  perform pg_temp.as_user('owner@t.test');
  perform public.hy_post_action(p, 'approve', now() - interval '1 minute');
  c := pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))');
  assert c::text = '1', 'claimed ' || c::text;
  assert pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))')::text = '0', 'claimed twice';
  assert (select status from public.hy_posts where id = p) = 'publishing', 'status publishing';
  r := pg_temp.svc(format('public.hy_post_result(%s,false,null,null,''LinkedIn returned 503'',true)', p)) #>> '{}';
  assert r = 'retry', 'first failure retries: ' || r;
  assert (select status from public.hy_posts where id = p) = 'approved', 'back to approved';
  assert (select next_attempt_at from public.hy_posts where id = p) > now(), 'backoff set';
  assert pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))')::text = '0', 'not claimed during backoff';
  update public.hy_posts set next_attempt_at = null where id = p;
  perform pg_temp.svc(format('(select count(*) from public.hy_post_claim_one(%s))', p));
  r := pg_temp.svc(format('public.hy_post_result(%s,false,null,null,''Not allowed'',false)', p)) #>> '{}';
  assert r = 'failed', 'permanent failure: ' || r;
  assert (select attempts from public.hy_posts where id = p) = 2, 'attempts counted';
  perform public.hy_post_action(p, 'retry');
  assert (select status from public.hy_posts where id = p) = 'approved', 'retry reopens';
  assert pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))')::text = '1', 'claimed again after retry';
  r := pg_temp.svc(format('public.hy_post_result(%s,true,''urn:li:share:42'',''https://www.linkedin.com/feed/update/urn:li:share:42'',null,false)', p)) #>> '{}';
  assert r = 'published', 'success: ' || r;
  assert (select method from public.hy_posts where id = p) = 'api', 'api method';
  assert pg_temp.svc(format('public.hy_post_result(%s,true,''urn:x'',''u'',null,false)', p)) #>> '{}' = 'ignored', 'result is recorded once';
  -- a post that is approved but not scheduled is never claimed
  p := public.hy_save_post(null, 'education', 'Unscheduled'); perform public.hy_post_action(p, 'approve');
  assert pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))')::text = '0', 'unscheduled claimed';
  -- five transient failures end as failed
  perform public.hy_post_action(p, 'schedule', now() - interval '1 minute');
  for i in 1..5 loop
    update public.hy_posts set next_attempt_at = null where id = p;
    perform pg_temp.svc('(select count(*) from public.hy_post_claim_due(5))');
    r := pg_temp.svc(format('public.hy_post_result(%s,false,null,null,''timeout'',true)', p)) #>> '{}';
  end loop;
  assert r = 'failed' and (select status from public.hy_posts where id = p) = 'failed', 'gives up after 5 tries: ' || r;
end $$;

-- 5. LinkedIn connection: service only.
do $$ begin
  assert pg_temp.denied($q$select public.hy_linkedin_get()$q$), 'authenticated can read the connection';
  assert pg_temp.denied($q$select public.hy_post_claim_due(5)$q$), 'authenticated can claim posts';
  assert pg_temp.denied($q$select * from public.hy_linkedin$q$), 'authenticated can read tokens table';
  assert pg_temp.denied($q$select * from public.hy_prospects$q$), 'authenticated can read prospects table';
  assert pg_temp.denied($q$select * from public.hy_posts$q$), 'authenticated can read posts table';
  perform pg_temp.svc($q$public.hy_linkedin_set('12345','enc-token','enc-refresh', now() + interval '60 days', 'Matt')$q$);
  assert (select org_id from public.hy_linkedin) = '12345', 'connection saved';
  perform pg_temp.as_user('owner@t.test');
  assert (public.hy_growth()->'linkedin'->>'connected')::boolean, 'owner sees connected';
  assert not (public.hy_growth()::text like '%enc-token%'), 'token leaked to the page';
  perform pg_temp.svc('public.hy_linkedin_clear()');
  assert (select count(*) from public.hy_linkedin) = 0, 'disconnected';
end $$;

rollback;
\echo growth tests passed
