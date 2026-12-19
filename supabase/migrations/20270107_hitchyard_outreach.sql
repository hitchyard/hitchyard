-- Outreach that runs by itself: one-to-one pitch emails to the researched opportunities (speaking, podcasts, events,
-- ads, partners), personal referral links for roundtable registrants, and search pings for new articles.
-- Pitch emails are off until the owner turns the switch on, go out one to one on weekdays (3 a day at most),
-- and stop when an item is marked declined, parked or done.

alter table public.hy_settings drop constraint hy_settings_key_check;
alter table public.hy_settings add constraint hy_settings_key_check
  check (key in ('confirmation','reminder','followup','digest','newsletter','address','pitches'));

alter table public.hy_channels
  add column email text not null default '' check (email = '' or (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' and char_length(email) <= 120)),
  add column pitch_sent_at timestamptz,
  add column pitch_followup_at timestamptz;
alter table public.hy_articles add column pinged_at timestamptz;

-- The wording of each pitch. Short, honest, one ask. The mailing address and the opt-out line are added when it is sent.
create function public.hy_pitch_text(p_strategy text, p_name text, p_org text, p_followup boolean default false) returns jsonb
language plpgsql immutable set search_path = '' as $$
declare who text := coalesce(nullif(p_org, ''), p_name); subj text; ask text;
  intro text := E'We run The Broker Ops Desk, a free peer group for independent freight brokers. Each month we hold a 45-minute Freight Ops Roundtable on one real operational problem, such as missing PODs, carrier fall-offs or detention disputes.';
begin
  if p_strategy = 'speaking' then
    subj := 'Speaker idea for ' || who;
    ask := E'We would like to offer a short, practical session built from what brokers tell us in those calls. If ' || who || E' takes speaker ideas, who should we send a one-page outline to?';
  elsif p_strategy = 'publicity' then
    subj := 'Guest idea for ' || who;
    ask := E'We would like to offer your audience a short guest conversation or article on fixing missing PODs and carrier fall-offs, drawn from those calls. If that could fit ' || who || E', what format works best?';
  elsif p_strategy = 'events' then
    subj := 'Free roundtable for brokers at ' || who;
    ask := E'Is there a way to share the roundtable with attendees of ' || who || E', such as a community partner listing or an event calendar? Who is the right person to ask?';
  elsif p_strategy = 'advertising' then
    subj := 'Media kit and rates for ' || who;
    ask := E'Could you send your media kit and current rates for a small test placement aimed at independent freight brokers?';
  elsif p_strategy = 'networking' then
    subj := 'Working together with ' || who;
    ask := E'Is there a way for our members and ' || who || E' to work together, or a contact for community partnerships?';
  else
    return null;
  end if;
  if p_followup then
    return jsonb_build_object('subject', 'Re: ' || subj,
      'body', E'Hello,\n\nA quick follow-up on my note last week about ' || who || E'. If it is not a fit, a one-word reply is enough and we will not write again.\n\nThank you,');
  end if;
  return jsonb_build_object('subject', subj, 'body', E'Hello,\n\n' || intro || E'\n\n' || ask || E'\n\nThank you,');
end $$;

-- Owner list gains the email, the exact pitch that will be sent and when it went out.
create or replace function public.hy_channels_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('pitch', public.hy_pitch_text(c.strategy, c.name, c.organization), 'signups',
      case when c.ref = '' then 0 else (select count(*) from public.hy_network_applications a where a.details = 'Came from: ' || c.ref) end)
    order by c.strategy, (c.status in ('done','declined','parked')), c.follow_up nulls last, c.id)
    from public.hy_channels c where c.venture = 'freight'), '[]'::jsonb);
end $$;

create or replace function public.hy_channel_save(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare s text := p->>'strategy'; nid bigint;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if coalesce(nullif(p->>'id',''), '') = '' then
    insert into public.hy_channels(strategy, name, organization, contact, email, url, status, cost, next_action, follow_up, event_date, notes)
    values (s, left(trim(coalesce(p->>'name','')),120), left(trim(coalesce(p->>'organization','')),120), left(trim(coalesce(p->>'contact','')),160),
            lower(left(trim(coalesce(p->>'email','')),120)),
            left(trim(coalesce(p->>'url','')),300), coalesce(nullif(p->>'status',''),'idea'), coalesce(nullif(p->>'cost','')::numeric, 0),
            left(trim(coalesce(p->>'next_action','')),300), nullif(p->>'follow_up','')::date, nullif(p->>'event_date','')::date,
            left(trim(coalesce(p->>'notes','')),1000))
    returning id into nid;
    update public.hy_channels set ref = (case s when 'direct' then 'dc' when 'networking' then 'nw' when 'speaking' then 'sp'
      when 'publicity' then 'pr' when 'events' then 'ev' else 'ad' end) || '-' || nid where id = nid;
  else
    update public.hy_channels set
      name = left(trim(coalesce(p->>'name', name)),120), organization = left(trim(coalesce(p->>'organization', organization)),120),
      contact = left(trim(coalesce(p->>'contact', contact)),160), email = lower(left(trim(coalesce(p->>'email', email)),120)), url = left(trim(coalesce(p->>'url', url)),300),
      status = coalesce(nullif(p->>'status',''), status), cost = coalesce(nullif(p->>'cost','')::numeric, cost),
      next_action = left(trim(coalesce(p->>'next_action', next_action)),300),
      follow_up = case when p ? 'follow_up' then nullif(p->>'follow_up','')::date else follow_up end,
      event_date = case when p ? 'event_date' then nullif(p->>'event_date','')::date else event_date end,
      result = left(trim(coalesce(p->>'result', result)),500), notes = left(trim(coalesce(p->>'notes', notes)),1000), updated_at = now()
    where id = (p->>'id')::bigint and venture = 'freight';
  end if;
end $$;

-- The switch (off until the owner turns it on) and the pitch queue the scheduler reads.
create or replace function public.hy_automation() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object('confirmation', public.hy_flag('confirmation'), 'reminder', public.hy_flag('reminder'),
    'followup', public.hy_flag('followup'), 'digest', public.hy_flag('digest'), 'newsletter', public.hy_flag('newsletter'),
    'pitches', coalesce((select enabled from public.hy_settings where venture = 'freight' and key = 'pitches'), false),
    'address', coalesce((select value from public.hy_settings where venture = 'freight' and key = 'address'), ''),
    'subscribers', (select count(*) from public.hy_subscribers where unsubscribed_at is null));
end $$;

create or replace function public.hy_set_automation(p_key text, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_key not in ('confirmation','reminder','followup','digest','newsletter','pitches') then raise exception 'Unknown switch'; end if;
  insert into public.hy_settings(key, enabled) values (p_key, p_on)
  on conflict (venture, key) do update set enabled = excluded.enabled, updated_at = now();
end $$;

create function public.hy_pitch_due(p_now timestamptz default now()) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare local timestamp := p_now at time zone 'America/Denver'; addr text; room int;
begin
  if not coalesce((select enabled from public.hy_settings where venture = 'freight' and key = 'pitches'), false) then return jsonb_build_object('status', 'off', 'items', '[]'::jsonb); end if;
  if extract(isodow from local) > 5 or extract(hour from local) not between 8 and 15 then return jsonb_build_object('status', 'quiet hours', 'items', '[]'::jsonb); end if;
  addr := coalesce((select value from public.hy_settings where venture = 'freight' and key = 'address'), '');
  if addr = '' then return jsonb_build_object('status', 'needs address', 'items', '[]'::jsonb); end if;
  room := 3 - (select count(*) from public.hy_channels c where c.venture = 'freight'
    and ((c.pitch_sent_at at time zone 'America/Denver')::date = local::date or (c.pitch_followup_at at time zone 'America/Denver')::date = local::date));
  if room <= 0 then return jsonb_build_object('status', 'daily limit', 'items', '[]'::jsonb); end if;
  return jsonb_build_object('status', 'ok', 'address', addr, 'items', coalesce((select jsonb_agg(x) from (
    select jsonb_build_object('id', c.id, 'email', c.email, 'kind', k.kind, 'name', c.name, 'text', public.hy_pitch_text(c.strategy, c.name, c.organization, k.kind = 'followup')) x
      from public.hy_channels c cross join lateral (select case when c.pitch_sent_at is null then 'first' else 'followup' end kind) k
     where c.venture = 'freight' and c.email <> '' and c.strategy <> 'direct'
       and ((c.pitch_sent_at is null and c.status in ('idea','researching'))
         or (c.pitch_sent_at < p_now - interval '7 days' and c.pitch_followup_at is null and c.status = 'contacted'))
     order by (k.kind = 'followup') desc, c.id limit room) t), '[]'::jsonb));
end $$;

create function public.hy_pitch_mark(p_id bigint, p_kind text, p_at timestamptz default now()) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_kind = 'first' then
    update public.hy_channels set pitch_sent_at = p_at, status = 'contacted', follow_up = (p_at at time zone 'America/Denver')::date + 7, updated_at = now(),
      next_action = 'Pitch email sent. Replies come to the Broker Ops Desk inbox.' where id = p_id and pitch_sent_at is null;
  elsif p_kind = 'followup' then
    update public.hy_channels set pitch_followup_at = p_at, follow_up = (p_at at time zone 'America/Denver')::date + 14, updated_at = now(),
      next_action = 'Follow-up sent. If there is no reply, park it.' where id = p_id and pitch_followup_at is null;
  end if;
end $$;

-- Referral links: each registration has a personal code. A sign-up through it is credited to that person and counts under Networking.
create or replace function public.hy_register_roundtable(p_name text, p_email text, p_company text, p_role text, p_challenge text,
  p_website text default '', p_details text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare is_new boolean; e text := lower(trim(coalesce(p_email,''))); rt public.hy_roundtables; pid bigint; reg public.hy_registrations; again boolean := false;
begin
  if coalesce(p_website,'') <> '' then return jsonb_build_object('ok', true); end if;
  is_new := public.hy_apply_network(p_name, p_email, p_company, p_role, p_challenge, p_website, p_details);
  select id into pid from public.hy_prospects where venture = 'freight' and lower(email) = e;
  select * into rt from public.hy_roundtables where venture = 'freight' and status = 'scheduled' and starts_at > now() order by starts_at limit 1;
  if rt.id is null then return jsonb_build_object('ok', true, 'new_application', is_new, 'registered', false, 'confirm', public.hy_flag('confirmation')); end if;
  select * into reg from public.hy_registrations where roundtable_id = rt.id and lower(email) = e;
  if reg.id is null then
    insert into public.hy_registrations(roundtable_id, prospect_id, name, email) values (rt.id, pid, left(trim(p_name),80), e) returning * into reg;
  else again := true; end if;
  return jsonb_build_object('ok', true, 'new_application', is_new, 'registered', true, 'already', again, 'token', reg.token, 'confirm', public.hy_flag('confirmation'),
    'ref', 'r-' || left(reg.token::text, 8),
    'roundtable', jsonb_build_object('title', rt.title, 'starts_at', rt.starts_at, 'link', rt.link), 'name', reg.name);
end $$;

create or replace function public.hy_roundtable_mail_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'reminders', case when not public.hy_flag('reminder') then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'starts_at', r.starts_at, 'link', r.link, 'token', g.token))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'scheduled' and r.starts_at > now() and r.starts_at < now() + interval '26 hours'
        and g.status in ('registered','confirmed') and g.reminder_sent_at is null), '[]') end,
    'followups', case when not public.hy_flag('followup') then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'status', g.status, 'token', g.token))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'done' and g.status in ('attended','no_show') and g.followup_sent_at is null), '[]') end)
$$;

-- Who brought people in, for the owner.
create function public.hy_referrals() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('name', g.name, 'code', n.code, 'signups', n.c) order by n.c desc, g.name)
    from (select substr(a.details, 12) code, count(*) c from public.hy_network_applications a where a.details like 'Came from: r-%' group by 1) n
    join (select 'r-' || left(token::text, 8) code, max(name) name from public.hy_registrations group by 1) g on g.code = n.code), '[]'::jsonb);
end $$;

-- Referral sign-ups count under Networking in the six-strategy report.
create or replace function public.hy_strategy_report() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare built jsonb := '{"direct":["dm","email"],"networking":["referral"],"publicity":["blog","linkedin-post"]}'::jsonb;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return (select jsonb_agg(jsonb_build_object(
      'strategy', s,
      'items', (select count(*) from public.hy_channels c where c.venture = 'freight' and c.strategy = s),
      'moving', (select count(*) from public.hy_channels c where c.venture = 'freight' and c.strategy = s and c.status in ('contacted','in_talks','booked')),
      'done', (select count(*) from public.hy_channels c where c.venture = 'freight' and c.strategy = s and c.status in ('booked','done')),
      'due', (select count(*) from public.hy_channels c where c.venture = 'freight' and c.strategy = s and c.follow_up <= current_date and c.status not in ('done','declined','parked')),
      'cost', (select coalesce(sum(c.cost), 0) from public.hy_channels c where c.venture = 'freight' and c.strategy = s),
      'signups', (select count(*) from public.hy_network_applications a where a.details like 'Came from: %' and (
          substr(a.details, 12) in (select c.ref from public.hy_channels c where c.venture = 'freight' and c.strategy = s and c.ref <> '')
          or substr(a.details, 12) in (select jsonb_array_elements_text(coalesce(built -> s, '[]'::jsonb)))
          or (s = 'networking' and a.details like 'Came from: r-%')))
    ) order by array_position(array['direct','networking','speaking','publicity','events','advertising'], s))
    from unnest(array['direct','networking','speaking','publicity','events','advertising']) s);
end $$;

-- New articles are announced to search engines once (IndexNow).
create function public.hy_index_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'slug', slug) order by id), '[]'::jsonb)
    from (select id, slug from public.hy_articles where venture = 'freight' and status = 'published' and pinged_at is null order by id limit 100) a
$$;
create function public.hy_index_mark(p_ids bigint[]) returns void
language sql security definer set search_path = '' as $$
  update public.hy_articles set pinged_at = now() where id = any(p_ids)
$$;

revoke execute on function public.hy_pitch_text(text,text,text,boolean), public.hy_pitch_due(timestamptz), public.hy_pitch_mark(bigint,text,timestamptz), public.hy_referrals(),
  public.hy_index_due(), public.hy_index_mark(bigint[]) from public, anon, authenticated;
grant execute on function public.hy_referrals() to authenticated;
grant execute on function public.hy_pitch_text(text,text,text,boolean) to authenticated;
grant execute on function public.hy_pitch_due(timestamptz), public.hy_pitch_mark(bigint,text,timestamptz), public.hy_index_due(), public.hy_index_mark(bigint[]) to service_role;
