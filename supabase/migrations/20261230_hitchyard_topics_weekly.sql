-- Article topic queue and the weekly routine checklist.
create table public.hy_topics (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  title text not null check (char_length(title) between 3 and 140),
  angle text not null default '' check (char_length(angle) <= 500),
  status text not null default 'idea' check (status in ('idea','drafted','used')),
  created_at timestamptz not null default now()
);
create table public.hy_weekly (
  venture text not null default 'freight',
  week_start date not null,
  step text not null check (step in ('find','talk','learn','follow','share','opportunity')),
  done boolean not null default true,
  primary key (venture, week_start, step)
);
alter table public.hy_topics enable row level security;
alter table public.hy_weekly enable row level security;
revoke all on public.hy_topics, public.hy_weekly from anon, authenticated;

create function public.hy_topics_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t) order by (t.status = 'idea') desc, t.id) from public.hy_topics t where t.venture = 'freight'), '[]');
end $$;

create function public.hy_save_topic(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if (p->>'id') is null then
    insert into public.hy_topics(title, angle) values (left(trim(p->>'title'),140), left(coalesce(p->>'angle',''),500));
  else
    update public.hy_topics set status = coalesce(nullif(p->>'status',''), status),
      title = coalesce(nullif(left(trim(p->>'title'),140),''), title), angle = coalesce(left(p->>'angle',500), angle)
    where id = (p->>'id')::bigint and venture = 'freight';
  end if;
end $$;

create function public.hy_delete_topic(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_topics where id = p_id and venture = 'freight';
end $$;

create function public.hy_weekly() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(step) from public.hy_weekly
    where venture = 'freight' and done and week_start = date_trunc('week', current_date)::date), '[]');
end $$;

create function public.hy_set_weekly(p_step text, p_done boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_step not in ('find','talk','learn','follow','share','opportunity') then raise exception 'Unknown step'; end if;
  insert into public.hy_weekly(week_start, step, done) values (date_trunc('week', current_date)::date, p_step, p_done)
  on conflict (venture, week_start, step) do update set done = excluded.done;
end $$;

revoke execute on function public.hy_topics_list(), public.hy_save_topic(jsonb), public.hy_delete_topic(bigint),
  public.hy_weekly(), public.hy_set_weekly(text, boolean) from public, anon, authenticated;
grant execute on function public.hy_topics_list(), public.hy_save_topic(jsonb), public.hy_delete_topic(bigint),
  public.hy_weekly(), public.hy_set_weekly(text, boolean) to authenticated;

insert into public.hy_topics(title, angle, status) values
 ('Check calls that go silent', 'What to do when a driver stops answering mid-load, and what to record.', 'idea'),
 ('Rate confirmation changes after dispatch', 'How to keep changes in writing and agreed by both sides.', 'idea'),
 ('Late delivery updates to customers', 'Telling the customer before they ask, and what to include.', 'idea'),
 ('Accessorial fees you forgot to bill', 'A simple end-of-load check so billable extras are not lost.', 'idea');
