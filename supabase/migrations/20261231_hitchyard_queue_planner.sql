-- Opportunity queue (extends the topic list) and the weekly action planner.
alter table public.hy_topics drop constraint hy_topics_status_check;
update public.hy_topics set status = case status when 'idea' then 'new' else 'addressed' end;
alter table public.hy_topics alter column status set default 'new';
alter table public.hy_topics add constraint hy_topics_status_check
  check (status in ('new','researching','validating','testing','addressed','parked'));
alter table public.hy_topics
  add column kind text not null default 'content' check (kind in ('problem','question','opportunity','insight','content','roundtable')),
  add column impact text not null default '' check (char_length(impact) <= 300),
  add column workaround text not null default '' check (char_length(workaround) <= 300),
  add column next_action text not null default '' check (char_length(next_action) <= 300),
  add column captured_on date not null default current_date;

create or replace function public.hy_save_topic(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare k text := coalesce(nullif(p->>'kind',''), 'content');
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if k not in ('problem','question','opportunity','insight','content','roundtable') then raise exception 'Unknown type'; end if;
  if (p->>'id') is null then
    insert into public.hy_topics(title, angle, kind, impact, workaround, next_action)
    values (left(trim(p->>'title'),140), left(coalesce(p->>'angle',''),500), k, left(coalesce(p->>'impact',''),300),
            left(coalesce(p->>'workaround',''),300), left(coalesce(p->>'next_action',''),300));
  else
    update public.hy_topics set
      title = coalesce(nullif(left(trim(p->>'title'),140),''), title), angle = coalesce(left(p->>'angle',500), angle),
      kind = coalesce(nullif(p->>'kind',''), kind), status = coalesce(nullif(p->>'status',''), status),
      impact = coalesce(left(p->>'impact',300), impact), workaround = coalesce(left(p->>'workaround',300), workaround),
      next_action = coalesce(left(p->>'next_action',300), next_action)
    where id = (p->>'id')::bigint and venture = 'freight';
  end if;
end $$;

create or replace function public.hy_topics_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t) order by (t.status in ('addressed','parked')), t.id desc)
                     from public.hy_topics t where t.venture = 'freight'), '[]');
end $$;

create table public.hy_week_plan (
  venture text not null default 'freight',
  week_start date not null,
  goal text not null default '' check (char_length(goal) <= 300),
  ingredients text[] not null default '{"","",""}',
  bottleneck text not null default '' check (char_length(bottleneck) <= 300),
  target_date date,
  daily jsonb not null default '{}',
  result text not null default '' check (char_length(result) <= 1500),
  review jsonb not null default '[]',
  primary key (venture, week_start)
);
alter table public.hy_week_plan enable row level security;
revoke all on public.hy_week_plan from anon, authenticated;

-- This week's plan and last week's plan (for the review and carry-forward).
create function public.hy_plan() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare w date := date_trunc('week', current_date)::date;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object('week', w,
    'current', (select to_jsonb(x) from public.hy_week_plan x where x.venture = 'freight' and x.week_start = w),
    'previous', (select to_jsonb(x) from public.hy_week_plan x where x.venture = 'freight' and x.week_start < w order by x.week_start desc limit 1));
end $$;

create function public.hy_save_plan(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
declare w date := date_trunc('week', current_date)::date;
  ing text[] := array(select left(coalesce(v,''),300) from jsonb_array_elements_text(coalesce(p->'ingredients','["","",""]')) v limit 3);
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  while cardinality(ing) < 3 loop ing := ing || ''::text; end loop;
  insert into public.hy_week_plan(week_start, goal, ingredients, bottleneck, target_date, daily, result, review)
  values (w, left(coalesce(p->>'goal',''),300), ing, left(coalesce(p->>'bottleneck',''),300), nullif(p->>'target_date','')::date,
          coalesce(p->'daily','{}'), left(coalesce(p->>'result',''),1500), coalesce(p->'review','[]'))
  on conflict (venture, week_start) do update set goal = excluded.goal, ingredients = excluded.ingredients,
    bottleneck = excluded.bottleneck, target_date = excluded.target_date, daily = excluded.daily,
    result = excluded.result, review = excluded.review;
end $$;

-- Start the new week from last week: keep the goal, ingredients, bottleneck and target date; clear the days and review.
create function public.hy_carry_forward() returns void
language plpgsql security definer set search_path = '' as $$
declare w date := date_trunc('week', current_date)::date; prev public.hy_week_plan;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  select * into prev from public.hy_week_plan where venture = 'freight' and week_start < w order by week_start desc limit 1;
  if prev.week_start is null then return; end if;
  insert into public.hy_week_plan(week_start, goal, ingredients, bottleneck, target_date)
  values (w, prev.goal, prev.ingredients, prev.bottleneck, prev.target_date)
  on conflict (venture, week_start) do update set goal = excluded.goal, ingredients = excluded.ingredients,
    bottleneck = excluded.bottleneck, target_date = excluded.target_date;
end $$;

create function public.hy_reset_weekly() returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_weekly where venture = 'freight' and week_start = date_trunc('week', current_date)::date;
end $$;

revoke execute on function public.hy_plan(), public.hy_save_plan(jsonb), public.hy_carry_forward(), public.hy_reset_weekly() from public, anon, authenticated;
grant execute on function public.hy_plan(), public.hy_save_plan(jsonb), public.hy_carry_forward(), public.hy_reset_weekly() to authenticated;
