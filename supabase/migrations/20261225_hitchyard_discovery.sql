-- Customer discovery: one record per interview, and a count of the problems that keep coming up.
-- Owner-only, like the rest of the Growth tools. Community membership never counts as product interest:
-- interest is recorded here, per interview, in `test_interest`.

create table public.hy_interviews (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  prospect_id bigint references public.hy_prospects(id) on delete set null,
  who text not null check (char_length(who) between 1 and 80),
  company text not null default '' check (char_length(company) <= 100),
  company_profile text not null default '' check (char_length(company_profile) <= 500),
  interviewed_on date not null default current_date,
  problems text[] not null default '{}'
    check (problems <@ array['carrier_fall_offs','detention_disputes','missing_paperwork','missed_pickups','shipment_delays','exception_communication','other']),
  frequency text not null default 'weekly' check (frequency in ('daily','weekly','monthly','rarely')),
  current_solutions text not null default '' check (char_length(current_solutions) <= 1000),
  impact text not null default '' check (char_length(impact) <= 1000),
  software text not null default '' check (char_length(software) <= 500),
  test_interest text not null default 'unknown' check (test_interest in ('unknown','no','maybe','yes')),
  follow_up_note text not null default '' check (char_length(follow_up_note) <= 500),
  follow_up date,
  notes text not null default '' check (char_length(notes) <= 2000),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.hy_interviews enable row level security;
revoke all on public.hy_interviews from anon, authenticated;

create function public.hy_discovery() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'interviews', coalesce((select jsonb_agg(to_jsonb(i) order by i.interviewed_on desc, i.id desc)
                              from public.hy_interviews i where i.venture = 'freight'), '[]'),
    'problems', coalesce((select jsonb_agg(jsonb_build_object('problem', p, 'interviews', n, 'often', often) order by n desc, p)
                            from (select u.p, count(*) n, count(*) filter (where u.frequency in ('daily','weekly')) often
                                    from (select unnest(problems) p, frequency from public.hy_interviews where venture = 'freight') u
                                   group by u.p) g), '[]'),
    'summary', jsonb_build_object(
      'interviews', (select count(*) from public.hy_interviews where venture = 'freight'),
      'want_to_test', (select count(*) from public.hy_interviews where venture = 'freight' and test_interest = 'yes'),
      'maybe', (select count(*) from public.hy_interviews where venture = 'freight' and test_interest = 'maybe')));
end $$;

create function public.hy_save_interview(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare i bigint := nullif(p->>'id','')::bigint; w text := trim(coalesce(p->>'who',''));
  probs text[] := coalesce(array(select jsonb_array_elements_text(coalesce(p->'problems','[]'))), '{}');
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if char_length(w) not between 1 and 80 then raise exception 'Enter who you interviewed'; end if;
  if i is null then
    insert into public.hy_interviews (who, company, company_profile, interviewed_on, problems, frequency, current_solutions, impact, software,
      test_interest, follow_up_note, follow_up, notes, prospect_id)
    values (w, left(trim(coalesce(p->>'company','')),100), left(coalesce(p->>'company_profile',''),500),
      coalesce(nullif(p->>'interviewed_on','')::date, current_date), probs, coalesce(nullif(p->>'frequency',''),'weekly'),
      left(coalesce(p->>'current_solutions',''),1000), left(coalesce(p->>'impact',''),1000), left(coalesce(p->>'software',''),500),
      coalesce(nullif(p->>'test_interest',''),'unknown'), left(coalesce(p->>'follow_up_note',''),500), nullif(p->>'follow_up','')::date,
      left(coalesce(p->>'notes',''),2000), nullif(p->>'prospect_id','')::bigint)
    returning id into i;
  else
    update public.hy_interviews set who = w, company = left(trim(coalesce(p->>'company','')),100),
      company_profile = left(coalesce(p->>'company_profile',''),500),
      interviewed_on = coalesce(nullif(p->>'interviewed_on','')::date, interviewed_on), problems = probs,
      frequency = coalesce(nullif(p->>'frequency',''), frequency), current_solutions = left(coalesce(p->>'current_solutions',''),1000),
      impact = left(coalesce(p->>'impact',''),1000), software = left(coalesce(p->>'software',''),500),
      test_interest = coalesce(nullif(p->>'test_interest',''), test_interest), follow_up_note = left(coalesce(p->>'follow_up_note',''),500),
      follow_up = nullif(p->>'follow_up','')::date, notes = left(coalesce(p->>'notes',''),2000),
      prospect_id = nullif(p->>'prospect_id','')::bigint, updated_at = now()
     where id = i and venture = 'freight';
    if not found then raise exception 'That interview was not found'; end if;
  end if;
  return i;
end $$;

create function public.hy_delete_interview(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_interviews where id = p_id and venture = 'freight';
end $$;

revoke execute on function public.hy_discovery(), public.hy_save_interview(jsonb), public.hy_delete_interview(bigint)
  from public, anon, authenticated;
grant execute on function public.hy_discovery(), public.hy_save_interview(jsonb), public.hy_delete_interview(bigint) to authenticated;
