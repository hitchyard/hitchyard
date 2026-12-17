-- Content engine: articles on hitchyard.com/blog, automatic LinkedIn drafts from each article, roundtable promotion
-- posts, and one-click approve-and-schedule. Nothing publishes without the owner's approval.

create table public.hy_articles (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  slug text not null check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$' and char_length(slug) <= 80),
  title text not null check (char_length(title) between 1 and 120),
  summary text not null default '' check (char_length(summary) <= 300),
  body text not null check (char_length(body) between 1 and 20000),
  status text not null default 'draft' check (status in ('draft','published')),
  published_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index on public.hy_articles (venture, slug);
alter table public.hy_articles enable row level security;
revoke all on public.hy_articles from anon, authenticated;

alter table public.hy_posts
  add column article_id bigint references public.hy_articles(id) on delete set null,
  add column roundtable_id bigint references public.hy_roundtables(id) on delete set null;

create function public.hy_articles_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'slug', a.slug, 'title', a.title, 'summary', a.summary, 'body', a.body,
    'status', a.status, 'published_at', a.published_at, 'posts', (select count(*) from public.hy_posts p where p.article_id = a.id))
    order by a.created_at desc) from public.hy_articles a where a.venture = 'freight'), '[]');
end $$;

create function public.hy_save_article(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare i bigint := nullif(p->>'id','')::bigint; t text := trim(coalesce(p->>'title','')); s text := lower(trim(coalesce(p->>'slug','')));
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if s = '' then s := trim(both '-' from regexp_replace(lower(t), '[^a-z0-9]+', '-', 'g')); s := left(s, 80); end if;
  if char_length(t) not between 1 and 120 then raise exception 'Enter a title'; end if;
  if s !~ '^[a-z0-9]+(-[a-z0-9]+)*$' then raise exception 'The web address can use letters, numbers and dashes only'; end if;
  if char_length(trim(coalesce(p->>'body',''))) not between 1 and 20000 then raise exception 'Write the article'; end if;
  if i is null then
    insert into public.hy_articles(slug, title, summary, body) values (s, t, left(trim(coalesce(p->>'summary','')),300), trim(p->>'body')) returning id into i;
  else
    update public.hy_articles set slug = s, title = t, summary = left(trim(coalesce(p->>'summary','')),300), body = trim(p->>'body'), updated_at = now()
     where id = i and venture = 'freight';
    if not found then raise exception 'That article was not found'; end if;
  end if;
  return i;
exception when unique_violation then raise exception 'Another article already uses that web address';
end $$;

-- Publishes the article and drafts LinkedIn posts from it: one intro post and one for each "## Heading" section (up to 4).
create function public.hy_publish_article(p_id bigint) returns int
language plpgsql security definer set search_path = '' as $$
declare a public.hy_articles; parts text[]; n int := 0; i int; head text; rest text; para text; url text;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  select * into a from public.hy_articles where id = p_id and venture = 'freight' for update;
  if not found then raise exception 'That article was not found'; end if;
  if a.status = 'published' then raise exception 'This article is already published'; end if;
  update public.hy_articles set status = 'published', published_at = now(), updated_at = now() where id = p_id;
  url := 'https://hitchyard.com/blog/' || a.slug;
  insert into public.hy_posts(category, body, article_id)
  values ('education', left(a.title || E'\n\n' || case when a.summary <> '' then a.summary else split_part(trim(a.body), E'\n\n', 1) end || E'\n\nRead it: ' || url, 3000), a.id);
  n := 1;
  parts := regexp_split_to_array(E'\n' || a.body, E'\n## ');
  for i in 2 .. least(array_length(parts, 1), 5) loop
    head := trim(split_part(parts[i], E'\n', 1));
    rest := trim(substr(parts[i], char_length(split_part(parts[i], E'\n', 1)) + 1));
    para := trim(split_part(rest, E'\n\n', 1));
    if head <> '' and para <> '' then
      insert into public.hy_posts(category, body, article_id)
      values ('education', left(head || E'\n\n' || para || E'\n\nFull article: ' || url, 3000), a.id);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;

-- Roundtable promotion drafts: two weeks, one week and one day before, 11:00 AM Mountain. Skips dates already past.
create function public.hy_roundtable_posts(p_id bigint) returns int
language plpgsql security definer set search_path = '' as $$
declare r public.hy_roundtables; n int := 0; d int; ts timestamptz; day_txt text; body text;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  select * into r from public.hy_roundtables where id = p_id and venture = 'freight' and status = 'scheduled';
  if not found then raise exception 'That roundtable is not scheduled'; end if;
  if exists (select 1 from public.hy_posts where roundtable_id = p_id) then raise exception 'Promotion posts were already made for this roundtable'; end if;
  day_txt := to_char(r.starts_at at time zone 'America/Denver', 'FMDay, FMMonth FMDD') || ' at ' || to_char(r.starts_at at time zone 'America/Denver', 'FMHH12:MI AM') || ' Mountain';
  foreach d in array array[14, 7, 1] loop
    ts := (((r.starts_at at time zone 'America/Denver')::date - d) + time '11:00') at time zone 'America/Denver';
    continue when ts < now() + interval '1 hour';
    body := case d
      when 14 then 'Freight Ops Roundtable: ' || day_txt || E'.\n\nOne real operational problem. 45 minutes. Free, for independent freight brokers who run their own desk.\n\nSave a seat: https://hitchyard.com/roundtable'
      when 7 then E'One week until the Freight Ops Roundtable.\n\nWe will start with one question: what is one shipment problem that still slips through the cracks before it becomes a delay?\n\n' || day_txt || E'. Free.\nSave a seat: https://hitchyard.com/roundtable'
      else E'Tomorrow: the Freight Ops Roundtable.\n\n' || day_txt || E'. 45 minutes, peer-led, free.\n\nStill room for brokers who want to compare notes on missing PODs, fall-offs and detention.\nSave a seat: https://hitchyard.com/roundtable' end;
    insert into public.hy_posts(category, body, roundtable_id, scheduled_at) values ('invitation', body, p_id, ts);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Approves every draft and schedules it: posts that already have a future date keep it; the rest take the next free
-- Tuesday or Thursday at 11:00 AM Mountain.
create function public.hy_approve_all() returns int
language plpgsql security definer set search_path = '' as $$
declare who text := public.hy_owner(); p public.hy_posts; n int := 0; d date; ts timestamptz; found_slot boolean;
begin
  if who is null then raise exception 'Not allowed'; end if;
  for p in select * from public.hy_posts where venture = 'freight' and status = 'draft' order by (scheduled_at is null), created_at, id for update loop
    if p.scheduled_at is not null and p.scheduled_at > now() then
      ts := p.scheduled_at;
    else
      ts := null; d := (now() at time zone 'America/Denver')::date;
      for k in 0 .. 180 loop
        if extract(dow from d + k) in (2, 4) then
          ts := (((d + k) + time '11:00') at time zone 'America/Denver');
          if ts > now() + interval '30 minutes' and not exists (select 1 from public.hy_posts x where x.scheduled_at = ts and x.status in ('approved','publishing','published')) then exit; end if;
          ts := null;
        end if;
      end loop;
      if ts is null then continue; end if;
    end if;
    update public.hy_posts set status = 'approved', approved_at = now(), approved_by = who, scheduled_at = ts, attempts = 0, last_error = '', next_attempt_at = null, updated_at = now() where id = p.id;
    n := n + 1;
  end loop;
  return n;
end $$;

-- Public, read-only: published articles.
create function public.hy_public_articles() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('slug', slug, 'title', title, 'summary', summary, 'published_at', published_at) order by published_at desc), '[]')
    from public.hy_articles where venture = 'freight' and status = 'published'
$$;
create function public.hy_public_article(p_slug text) returns jsonb
language sql stable security definer set search_path = '' as $$
  select (select jsonb_build_object('slug', slug, 'title', title, 'summary', summary, 'body', body, 'published_at', published_at)
            from public.hy_articles where venture = 'freight' and status = 'published' and slug = p_slug)
$$;

revoke execute on function public.hy_articles_list(), public.hy_save_article(jsonb), public.hy_publish_article(bigint),
  public.hy_roundtable_posts(bigint), public.hy_approve_all(), public.hy_public_articles(), public.hy_public_article(text) from public, anon, authenticated;
grant execute on function public.hy_articles_list(), public.hy_save_article(jsonb), public.hy_publish_article(bigint),
  public.hy_roundtable_posts(bigint), public.hy_approve_all() to authenticated;
grant execute on function public.hy_public_articles(), public.hy_public_article(text) to anon, authenticated;
