-- On/off switches for the automatic emails. Everything is on until the owner turns it off.
create table public.hy_settings (
  venture text not null default 'freight',
  key text not null check (key in ('confirmation','reminder','followup','digest')),
  enabled boolean not null,
  updated_at timestamptz not null default now(),
  primary key (venture, key)
);
alter table public.hy_settings enable row level security;
revoke all on public.hy_settings from anon, authenticated;

create function public.hy_flag(p_key text) returns boolean
language sql stable security definer set search_path = '' as $$
  select coalesce((select enabled from public.hy_settings where venture = 'freight' and key = p_key), true)
$$;
revoke execute on function public.hy_flag(text) from public, anon, authenticated;

create function public.hy_automation() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object('confirmation', public.hy_flag('confirmation'), 'reminder', public.hy_flag('reminder'),
                            'followup', public.hy_flag('followup'), 'digest', public.hy_flag('digest'));
end $$;

create function public.hy_set_automation(p_key text, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_key not in ('confirmation','reminder','followup','digest') then raise exception 'Unknown switch'; end if;
  insert into public.hy_settings(key, enabled) values (p_key, p_on)
  on conflict (venture, key) do update set enabled = excluded.enabled, updated_at = now();
end $$;

-- The lists the schedulers read now respect the switches.
create or replace function public.hy_roundtable_mail_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'reminders', case when not public.hy_flag('reminder') then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'starts_at', r.starts_at, 'link', r.link))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'scheduled' and r.starts_at > now() and r.starts_at < now() + interval '26 hours'
        and g.status in ('registered','confirmed') and g.reminder_sent_at is null), '[]') end,
    'followups', case when not public.hy_flag('followup') then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'status', g.status, 'token', g.token))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'done' and g.status in ('attended','no_show') and g.followup_sent_at is null), '[]') end)
$$;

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
  ) t
$$;

-- Registration tells the server whether to send the confirmation email.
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
    'roundtable', jsonb_build_object('title', rt.title, 'starts_at', rt.starts_at, 'link', rt.link), 'name', reg.name);
end $$;

revoke execute on function public.hy_automation(), public.hy_set_automation(text, boolean) from public, anon, authenticated;
grant execute on function public.hy_automation(), public.hy_set_automation(text, boolean) to authenticated;
