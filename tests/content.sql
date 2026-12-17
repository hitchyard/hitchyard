-- Database tests: articles, automatic LinkedIn drafts, roundtable promotion posts, approve-and-schedule, public reading.
begin;
delete from public.hy_registrations; delete from public.hy_roundtables; delete from public.hy_posts; delete from public.hy_articles;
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

select pg_temp.as_user('member@t.test');
do $$ begin
  assert pg_temp.fails($q$select public.hy_save_article('{"title":"X","body":"Y"}')$q$, 'Not allowed'), 'member writes article';
  assert pg_temp.fails($q$select public.hy_approve_all()$q$, 'Not allowed'), 'member approves';
  assert pg_temp.fails($q$select public.hy_roundtable_posts(1)$q$, 'Not allowed'), 'member makes promo';
end $$;

select pg_temp.as_user('owner@t.test');
do $$ declare a bigint; n int; rt bigint; d jsonb; cnt int; first_ts timestamptz; dups int; begin
  a := public.hy_save_article(jsonb_build_object('title', 'Stop Chasing Missing PODs', 'summary', 'A short routine that catches them early.',
    'body', E'Intro paragraph about PODs.\n\n## Ask before pickup\nTell the carrier at booking that a signed POD is part of the job.\n\nMore detail.\n\n## Check at delivery\nCall the receiver the same day.\n\n## Escalate on day two\nOne clear email.'));
  assert (select slug from public.hy_articles where id = a) = 'stop-chasing-missing-pods', 'slug made from title';
  assert pg_temp.fails($q$select public.hy_save_article('{"title":"Stop Chasing Missing PODs","body":"x"}')$q$, 'already uses'), 'duplicate slug';
  assert public.hy_public_article('stop-chasing-missing-pods') is null, 'draft is not public';
  assert jsonb_array_length(public.hy_public_articles()) = 0, 'no public list for drafts';
  n := public.hy_publish_article(a);
  assert n = 4, 'intro plus three sections: ' || n;
  assert (select count(*) from public.hy_posts where article_id = a and status = 'draft') = 4, 'drafts';
  assert (select count(*) from public.hy_posts where article_id = a and body like '%https://hitchyard.com/blog/stop-chasing-missing-pods') = 4, 'every post links back';
  assert (select body from public.hy_posts where article_id = a and body like 'Ask before pickup%') like E'%signed POD is part of the job.\n\nFull article:%', 'section post uses heading and first paragraph';
  assert pg_temp.fails(format('select public.hy_publish_article(%s)', a), 'already published'), 'no double publishing';
  assert public.hy_public_article('stop-chasing-missing-pods')->>'title' = 'Stop Chasing Missing PODs', 'public can read it now';
  assert jsonb_array_length(public.hy_public_articles()) = 1, 'listed';

  rt := public.hy_save_roundtable(jsonb_build_object('title', 'Freight Ops Roundtable', 'starts_at', (now() + interval '30 days')::text));
  assert public.hy_roundtable_posts(rt) = 3, 'three promotion posts';
  assert pg_temp.fails(format('select public.hy_roundtable_posts(%s)', rt), 'already made'), 'only once';
  assert (select count(*) from public.hy_posts where roundtable_id = rt and category = 'invitation' and scheduled_at < (select starts_at from public.hy_roundtables where id = rt)) = 3, 'all before the event';
  assert (select count(*) from public.hy_posts where roundtable_id = rt and body like '%https://hitchyard.com/roundtable') = 3, 'registration link';
  -- a roundtable only 3 days away only gets the day-before post
  rt := public.hy_save_roundtable(jsonb_build_object('title', 'Soon', 'starts_at', (now() + interval '3 days')::text));
  assert public.hy_roundtable_posts(rt) = 1, 'past dates skipped';

  cnt := public.hy_approve_all();
  assert cnt = 8, 'approved all drafts: ' || cnt;
  assert (select count(*) from public.hy_posts where status = 'draft') = 0, 'no drafts left';
  assert (select count(*) from public.hy_posts where status = 'approved' and scheduled_at is null) = 0, 'every approved post has a time';
  select count(*) into dups from (select scheduled_at from public.hy_posts where status = 'approved' and article_id is not null group by 1 having count(*) > 1) x;
  assert dups = 0, 'article posts get separate slots';
  assert (select bool_and(extract(dow from scheduled_at at time zone 'America/Denver') in (2,4) and (scheduled_at at time zone 'America/Denver')::time = '11:00') from public.hy_posts where article_id = a), 'Tue/Thu 11:00 Mountain';
  assert (select min(scheduled_at) from public.hy_posts where article_id = a) > now(), 'in the future';
  assert public.hy_approve_all() = 0, 'nothing left to approve';
end $$;

do $$ begin
  set local role anon;
  begin perform public.hy_articles_list(); assert false, 'anon lists articles'; exception when insufficient_privilege then null; end;
  begin perform public.hy_approve_all(); assert false, 'anon approves'; exception when insufficient_privilege then null; end;
  perform public.hy_public_articles();
  reset role;
end $$;
rollback;
\echo content tests passed
