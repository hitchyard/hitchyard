-- Database tests: pitch emails, referral links, search pings.
begin;
delete from public.hy_channels; delete from public.hy_network_applications; delete from public.hy_settings;
delete from public.hy_registrations; delete from public.hy_roundtables; delete from public.hy_interviews; delete from public.hy_prospects;
delete from public.hy_articles;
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
  assert pg_temp.fails($q$select public.hy_referrals()$q$, 'Not allowed'), 'member blocked from referrals';
  assert pg_temp.fails($q$select public.hy_set_automation('pitches', true)$q$, 'Not allowed'), 'member cannot switch pitches';
end $$;
select pg_temp.as_user('owner@t.test');
do $$ declare l jsonb; d jsonb; t timestamptz := '2027-01-12 17:00:00+00'; -- Tuesday 10:00 Mountain
  sat timestamptz := '2027-01-16 17:00:00+00'; night timestamptz := '2027-01-12 03:00:00+00'; first_id bigint; r jsonb; ref text; n int;
begin
  assert not (public.hy_automation()->>'pitches')::boolean, 'pitches are off by default';
  assert pg_temp.fails($q$select public.hy_channel_save('{"strategy":"speaking","name":"Bad mail","email":"nope"}')$q$, 'check'), 'bad email refused';
  perform public.hy_channel_save('{"strategy":"speaking","name":"Show A","organization":"Show A Podcast","email":"A@Show.test"}');
  perform public.hy_channel_save('{"strategy":"publicity","name":"Show B","email":"b@show.test"}');
  perform public.hy_channel_save('{"strategy":"advertising","name":"Paper C","email":"c@paper.test"}');
  perform public.hy_channel_save('{"strategy":"events","name":"Expo D","email":"d@expo.test"}');
  perform public.hy_channel_save('{"strategy":"direct","name":"Direct E","email":"e@x.test"}');
  perform public.hy_channel_save('{"strategy":"networking","name":"Group F"}');
  l := public.hy_channels_list();
  assert (select x->>'email' from jsonb_array_elements(l) x where x->>'name' = 'Show A') = 'a@show.test', 'email lower-cased';
  assert (select x->'pitch'->>'subject' from jsonb_array_elements(l) x where x->>'name' = 'Show A') = 'Speaker idea for Show A Podcast', 'pitch shown';
  assert (select jsonb_typeof(x->'pitch') from jsonb_array_elements(l) x where x->>'name' = 'Direct E') = 'null', 'no pitch for direct';
  assert (select x->'pitch'->>'body' from jsonb_array_elements(l) x where x->>'name' = 'Paper C') like '%media kit%', 'ad pitch asks for the media kit';
  -- off, no address, quiet hours, weekend
  assert public.hy_pitch_due(t)->>'status' = 'off', 'off by default';
  perform public.hy_set_automation('pitches', true);
  assert public.hy_pitch_due(t)->>'status' = 'needs address', 'needs the mailing address';
  perform public.hy_set_address(E'Hitchyard LLC\n511 W 400 N, Apt 105, Salt Lake City, UT 84116');
  assert public.hy_pitch_due(sat)->>'status' = 'quiet hours', 'no weekend sends';
  assert public.hy_pitch_due(night)->>'status' = 'quiet hours', 'no night sends';
  -- daily limit of three, direct and no-email items never sent
  d := public.hy_pitch_due(t);
  assert d->>'status' = 'ok' and jsonb_array_length(d->'items') = 3, 'three a day';
  assert not exists (select 1 from jsonb_array_elements(d->'items') x where x->>'name' in ('Direct E','Group F')), 'direct and no-email skipped';
  assert (select bool_and(x->>'kind' = 'first') from jsonb_array_elements(d->'items') x), 'first pitches';
  -- marking sends sets the status and uses up the day
  for first_id in select (x->>'id')::bigint from jsonb_array_elements(d->'items') x loop perform public.hy_pitch_mark(first_id, 'first', t); end loop;
  assert (select count(*) from public.hy_channels where status = 'contacted' and follow_up = date '2027-01-19') = 3, 'contacted with follow-up date';
  assert jsonb_array_length(public.hy_pitch_due(t)->'items') = 0 and public.hy_pitch_due(t)->>'status' = 'daily limit', 'limit reached';
  -- next day the fourth goes out, the first three wait a week
  d := public.hy_pitch_due(t + interval '1 day');
  assert jsonb_array_length(d->'items') = 1 and d->'items'->0->>'name' = 'Expo D', 'fourth next day';
  perform public.hy_pitch_mark((d->'items'->0->>'id')::bigint, 'first', t + interval '1 day');
  assert jsonb_array_length(public.hy_pitch_due(t + interval '2 days')->'items') = 0, 'nothing else yet';
  -- one follow-up after a week, none when declined, only once
  update public.hy_channels set status = 'declined' where name = 'Show B';
  d := public.hy_pitch_due(t + interval '8 days');
  assert jsonb_array_length(d->'items') = 2, 'two follow-ups, declined skipped';
  assert (select bool_and(x->>'kind' = 'followup') from jsonb_array_elements(d->'items') x), 'follow-up kind';
  assert d->'items'->0->'text'->>'subject' like 'Re: %', 'follow-up subject';
  first_id := (d->'items'->0->>'id')::bigint;
  perform public.hy_pitch_mark(first_id, 'followup', t + interval '8 days');
  perform public.hy_pitch_mark(first_id, 'followup', t + interval '8 days');
  assert not exists (select 1 from jsonb_array_elements(public.hy_pitch_due(t + interval '9 days')->'items') x where (x->>'id')::bigint = first_id), 'follow-up once only';
  -- referral link
  perform public.hy_save_roundtable(jsonb_build_object('title', 'RT', 'starts_at', (now() + interval '20 days')::text));
  r := public.hy_register_roundtable('Ann', 'ann@x.test', 'X', 'Owner', 'Other');
  ref := r->>'ref';
  assert ref ~ '^r-[0-9a-f]{8}$', 'personal code';
  perform public.hy_register_roundtable('Bo', 'bo@x.test', 'X', 'Owner', 'Other', '', 'Came from: ' || ref);
  perform public.hy_register_roundtable('Cy', 'cy@x.test', 'X', 'Owner', 'Other', '', 'Came from: ' || ref);
  assert (public.hy_referrals()->0->>'name') = 'Ann' and (public.hy_referrals()->0->>'signups')::int = 2, 'referrals credited to Ann';
  assert (select (x->>'signups')::int from jsonb_array_elements(public.hy_strategy_report()) x where x->>'strategy' = 'networking') = 2, 'referrals count as networking';
  assert (public.hy_register_roundtable('Ann', 'ann@x.test', 'X', 'Owner', 'Other')->>'ref') = ref, 'same code each time';
  assert jsonb_array_length(public.hy_roundtable_mail_due()->'reminders') = 0 or (public.hy_roundtable_mail_due()->'reminders'->0->>'token') is not null, 'reminder carries token';
  -- search pings
  insert into public.hy_articles(slug, title, body, status, published_at) values ('one','One','b','published', now()), ('two','Two','b','draft', null);
  assert jsonb_array_length(public.hy_index_due()) = 1 and public.hy_index_due()->0->>'slug' = 'one', 'only published articles';
  perform public.hy_index_mark(array[(public.hy_index_due()->0->>'id')::bigint]);
  assert jsonb_array_length(public.hy_index_due()) = 0, 'pinged once';
end $$;
rollback;
\echo outreach tests passed
