-- Database tests: subscribers and the new-article email.
begin;
delete from public.hy_digest_log; delete from public.hy_subscribers; delete from public.hy_settings;
delete from public.hy_registrations; delete from public.hy_roundtables; delete from public.hy_interviews; delete from public.hy_prospects;
delete from public.hy_members; delete from public.hy_sessions; delete from auth.users; delete from public.hy_posts; delete from public.hy_articles;
insert into auth.users(email) values ('owner@t.test'), ('member@t.test');
insert into public.hy_sessions(team_name) values ('Hitchyard'), ('Acme');
insert into public.hy_members(user_id, session_id, name, is_owner)
  select u.id, s.id, 'X', u.email = 'owner@t.test' from auth.users u join public.hy_sessions s
    on (u.email = 'owner@t.test' and s.team_name = 'Hitchyard') or (u.email = 'member@t.test' and s.team_name = 'Acme');
create function pg_temp.as_user(e text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', (select id::text from auth.users where email = e), false) $$;
create function pg_temp.fails(q text, expect text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return sqlerrm like '%' || expect || '%'; end $$;
do $$ declare t uuid; due jsonb; a bigint; begin
  assert pg_temp.fails($q$select public.hy_subscribe('A','not-an-email')$q$, 'valid email'), 'bad email';
  perform public.hy_subscribe('Ann', ' Ann@X.test ', 'roundtable'); perform public.hy_subscribe('Ann', 'ann@x.test');
  perform public.hy_subscribe('Bot', 'bot@x.test', 'blog', 'http://spam');
  assert (select count(*) from public.hy_subscribers) = 1, 'one subscriber, honeypot ignored, duplicate merged';
  -- an article published before she joined is not sent
  insert into public.hy_articles(slug, title, summary, body, status, published_at) values ('old', 'Old', 's', 'b', 'published', now() - interval '3 days') returning id into a;
  update public.hy_subscribers set created_at = now() - interval '1 day';
  insert into public.hy_articles(slug, title, summary, body, status, published_at) values ('new', 'New one', 'Sum', 'b', 'published', now() - interval '1 hour');
  assert public.hy_digest_due()->>'status' = 'needs address', 'needs address first';
  perform pg_temp.as_user('member@t.test');
  assert pg_temp.fails($q$select public.hy_set_address('1 Main St')$q$, 'Not allowed'), 'member sets address';
  perform pg_temp.as_user('owner@t.test');
  perform public.hy_set_address('1 Main St, Provo UT');
  due := public.hy_digest_due();
  assert due->>'status' = 'ok' and jsonb_array_length(due->'items') = 1 and due->'items'->0->>'slug' = 'new', 'only the new article';
  assert jsonb_array_length(due->'items'->0->'subscribers') = 1, 'one recipient';
  perform public.hy_digest_mark((due->'items'->0->>'id')::bigint, array[(select id from public.hy_subscribers)]);
  assert jsonb_array_length(public.hy_digest_due()->'items') = 0, 'not sent twice';
  perform public.hy_set_automation('newsletter', false);
  assert public.hy_digest_due()->>'status' = 'off', 'switch off';
  perform public.hy_set_automation('newsletter', true);
  assert (public.hy_automation()->>'subscribers')::int = 1, 'count shown';
  t := (select token from public.hy_subscribers);
  assert public.hy_unsubscribe(t), 'unsubscribe works';
  assert (public.hy_automation()->>'subscribers')::int = 0, 'count drops';
  assert not public.hy_unsubscribe(gen_random_uuid()), 'unknown token';
  perform public.hy_subscribe('Ann', 'ann@x.test');
  assert (public.hy_automation()->>'subscribers')::int = 1, 'can opt back in';
end $$;
-- newsletters
select pg_temp.as_user('member@t.test');
do $$ begin assert pg_temp.fails($q$select public.hy_newsletters_list()$q$, 'Not allowed'), 'member list'; end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare id1 bigint; d jsonb; begin
  perform public.hy_subscribe('Cy', 'cy@x.test'); perform public.hy_subscribe('Di', 'di@x.test');
  perform public.hy_save_newsletter('{"subject":"January recap","body":"Here is what we covered at the roundtable this month."}');
  id1 := (select max(id) from public.hy_newsletters);
  assert public.hy_newsletter_due()->'newsletter' = 'null'::jsonb, 'drafts are never sent';
  perform public.hy_newsletter_action(id1, 'test');
  d := public.hy_newsletter_due();
  assert (d->>'test')::boolean and jsonb_array_length(d->'subscribers') = 0, 'test goes to nobody but the owner';
  assert public.hy_newsletter_due()->'newsletter' = 'null'::jsonb, 'test flag cleared';
  perform public.hy_newsletter_action(id1, 'send');
  d := public.hy_newsletter_due();
  assert jsonb_array_length(d->'subscribers') = 3, 'all active subscribers';
  perform public.hy_newsletter_mark(id1, array(select id from public.hy_subscribers where email <> 'di@x.test'));
  d := public.hy_newsletter_due();
  assert jsonb_array_length(d->'subscribers') = 1 and d->'subscribers'->0->>'email' = 'di@x.test', 'only those not yet sent';
  perform public.hy_newsletter_mark(id1, array[(select id from public.hy_subscribers where email = 'di@x.test')]);
  assert public.hy_newsletter_due()->'newsletter' = 'null'::jsonb, 'finished';
  assert (select status from public.hy_newsletters where id = id1) = 'sent', 'marked sent';
  perform public.hy_save_newsletter(jsonb_build_object('id', id1, 'subject', 'Changed', 'body', 'Changed body text that is long enough'));
  assert (select subject from public.hy_newsletters where id = id1) = 'January recap', 'sent issues cannot be edited';
  perform public.hy_unsubscribe((select token from public.hy_subscribers where email = 'cy@x.test'));
  perform public.hy_save_newsletter('{"subject":"Second issue","body":"Another issue with enough body text."}');
  perform public.hy_newsletter_action((select max(id) from public.hy_newsletters), 'send');
  assert jsonb_array_length(public.hy_newsletter_due()->'subscribers') = 2, 'unsubscribed people skipped';
end $$;
rollback;
\echo newsletter tests passed
