-- The six Get Clients Now strategies feed one list. Each opportunity (a referral partner, a podcast, a publication,
-- an event, an ad placement, a direct-contact target) has a status, a follow-up date, a cost and a tracking link.
-- Sign-ups are credited to an item when the application came through its link (?ref=CODE).
create table public.hy_channels (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  strategy text not null check (strategy in ('direct','networking','speaking','publicity','events','advertising')),
  name text not null check (char_length(name) between 2 and 120),
  organization text not null default '' check (char_length(organization) <= 120),
  contact text not null default '' check (char_length(contact) <= 160),
  url text not null default '' check (char_length(url) <= 300),
  status text not null default 'idea' check (status in ('idea','researching','contacted','in_talks','booked','done','declined','parked')),
  cost numeric(10,2) not null default 0 check (cost >= 0),
  ref text not null default '' check (char_length(ref) <= 40),
  next_action text not null default '' check (char_length(next_action) <= 300),
  follow_up date,
  event_date date,
  result text not null default '' check (char_length(result) <= 500),
  notes text not null default '' check (char_length(notes) <= 1000),
  source text not null default 'manual' check (source in ('manual','research')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on public.hy_channels (venture, strategy, status);
alter table public.hy_channels enable row level security;
revoke all on public.hy_channels from anon, authenticated;

create function public.hy_channels_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(c) || jsonb_build_object('signups',
      case when c.ref = '' then 0 else (select count(*) from public.hy_network_applications a where a.details = 'Came from: ' || c.ref) end)
    order by c.strategy, (c.status in ('done','declined','parked')), c.follow_up nulls last, c.id)
    from public.hy_channels c where c.venture = 'freight'), '[]'::jsonb);
end $$;

create function public.hy_channel_save(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare s text := p->>'strategy'; nid bigint;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if coalesce(nullif(p->>'id',''), '') = '' then
    insert into public.hy_channels(strategy, name, organization, contact, url, status, cost, next_action, follow_up, event_date, notes)
    values (s, left(trim(coalesce(p->>'name','')),120), left(trim(coalesce(p->>'organization','')),120), left(trim(coalesce(p->>'contact','')),160),
            left(trim(coalesce(p->>'url','')),300), coalesce(nullif(p->>'status',''),'idea'), coalesce(nullif(p->>'cost','')::numeric, 0),
            left(trim(coalesce(p->>'next_action','')),300), nullif(p->>'follow_up','')::date, nullif(p->>'event_date','')::date,
            left(trim(coalesce(p->>'notes','')),1000))
    returning id into nid;
    update public.hy_channels set ref = (case s when 'direct' then 'dc' when 'networking' then 'nw' when 'speaking' then 'sp'
      when 'publicity' then 'pr' when 'events' then 'ev' else 'ad' end) || '-' || nid where id = nid;
  else
    update public.hy_channels set
      name = left(trim(coalesce(p->>'name', name)),120), organization = left(trim(coalesce(p->>'organization', organization)),120),
      contact = left(trim(coalesce(p->>'contact', contact)),160), url = left(trim(coalesce(p->>'url', url)),300),
      status = coalesce(nullif(p->>'status',''), status), cost = coalesce(nullif(p->>'cost','')::numeric, cost),
      next_action = left(trim(coalesce(p->>'next_action', next_action)),300),
      follow_up = case when p ? 'follow_up' then nullif(p->>'follow_up','')::date else follow_up end,
      event_date = case when p ? 'event_date' then nullif(p->>'event_date','')::date else event_date end,
      result = left(trim(coalesce(p->>'result', result)),500), notes = left(trim(coalesce(p->>'notes', notes)),1000), updated_at = now()
    where id = (p->>'id')::bigint and venture = 'freight';
  end if;
end $$;

create function public.hy_channel_delete(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_channels where id = p_id and venture = 'freight';
end $$;

-- One row per strategy: how many opportunities, how many are moving, what is due, what it cost, who signed up.
create function public.hy_strategy_report() returns jsonb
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
          or substr(a.details, 12) in (select jsonb_array_elements_text(coalesce(built -> s, '[]'::jsonb)))))
    ) order by array_position(array['direct','networking','speaking','publicity','events','advertising'], s))
    from unnest(array['direct','networking','speaking','publicity','events','advertising']) s);
end $$;

-- Channel follow-ups join the daily "follow up today" email and list.
create or replace function public.hy_followups_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case when not public.hy_flag('digest') then '[]'::jsonb else coalesce(jsonb_agg(x order by x->>'due'), '[]'::jsonb) end from (
    select jsonb_build_object('kind', 'prospect', 'who', p.name, 'company', p.company, 'status', p.status,
                              'note', p.notes, 'due', p.follow_up) x
      from public.hy_prospects p
     where p.venture = 'freight' and p.follow_up <= current_date and p.status not in ('member', 'not_interested')
    union all
    select jsonb_build_object('kind', 'interview', 'who', i.who, 'company', i.company, 'status', i.test_interest,
                              'note', i.follow_up_note, 'due', i.follow_up)
      from public.hy_interviews i where i.venture = 'freight' and i.follow_up <= current_date
    union all
    select jsonb_build_object('kind', 'channel', 'who', c.name, 'company', c.organization, 'status', c.status,
                              'note', c.next_action, 'due', c.follow_up)
      from public.hy_channels c where c.venture = 'freight' and c.follow_up <= current_date and c.status not in ('done','declined','parked')
  ) t
$$;

revoke execute on function public.hy_channels_list(), public.hy_channel_save(jsonb), public.hy_channel_delete(bigint), public.hy_strategy_report() from public, anon, authenticated;
grant execute on function public.hy_channels_list(), public.hy_channel_save(jsonb), public.hy_channel_delete(bigint), public.hy_strategy_report() to authenticated;
