-- Growth tools for the Hitchyard owner: a list of people to invite and a queue of LinkedIn posts
-- that the owner approves, schedules and (when LinkedIn access is connected) publishes automatically.
-- Everything is owner-only. `venture` keeps each business's records separate if a second one is added.

create table public.hy_posts (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  category text not null default 'education'
    check (category in ('education','operations','discussion','announcement','poll','product','invitation')),
  body text not null check (char_length(body) between 1 and 3000),
  status text not null default 'draft' check (status in ('draft','approved','rejected','publishing','published','failed')),
  scheduled_at timestamptz,
  approved_at timestamptz,
  approved_by text,
  method text check (method in ('api','manual')),
  published_at timestamptz,
  linkedin_urn text,
  linkedin_url text,
  attempts int not null default 0,
  last_error text not null default '',
  next_attempt_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.hy_prospects (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  name text not null check (char_length(name) between 1 and 80),
  company text not null default '' check (char_length(company) <= 100),
  title text not null default '' check (char_length(title) <= 80),
  linkedin_url text not null default '' check (char_length(linkedin_url) <= 200),
  email text not null default '' check (char_length(email) <= 120),
  status text not null default 'identified'
    check (status in ('identified','invited','interested','applied','member','not_interested')),
  qualified boolean not null default false,
  source text not null default 'manual' check (source in ('manual','csv','linkedin_post','application')),
  post_id bigint references public.hy_posts(id) on delete set null,
  notes text not null default '' check (char_length(notes) <= 1000),
  last_contact date,
  follow_up date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index hy_prospects_email on public.hy_prospects (venture, lower(email)) where email <> '';
create unique index hy_prospects_linkedin on public.hy_prospects (venture, lower(linkedin_url)) where linkedin_url <> '';

-- The LinkedIn connection. Tokens are stored encrypted by the server; this table is service-only.
create table public.hy_linkedin (
  venture text primary key default 'freight',
  org_id text not null check (org_id ~ '^[0-9]{1,20}$'),
  token_enc text not null,
  refresh_enc text,
  expires_at timestamptz not null,
  connected_by text,
  connected_at timestamptz not null default now(),
  warned_at timestamptz
);

alter table public.hy_posts enable row level security;
alter table public.hy_prospects enable row level security;
alter table public.hy_linkedin enable row level security;
revoke all on public.hy_posts, public.hy_prospects, public.hy_linkedin from anon, authenticated;

create function public.hy_owner() returns text
language sql stable security definer set search_path = '' as $$
  select m.name from public.hy_members m where m.user_id = auth.uid() and m.is_owner limit 1
$$;

-- Everything the Growth page shows.
create function public.hy_growth() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare l public.hy_linkedin;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  select * into l from public.hy_linkedin where venture = 'freight';
  return jsonb_build_object(
    'prospects', coalesce((select jsonb_agg(to_jsonb(p) order by p.id desc) from public.hy_prospects p where p.venture = 'freight'), '[]'),
    'posts', coalesce((select jsonb_agg(to_jsonb(x) order by coalesce(x.scheduled_at, x.created_at) desc)
                         from public.hy_posts x where x.venture = 'freight'), '[]'),
    'linkedin', jsonb_build_object('connected', l.venture is not null, 'org_id', l.org_id, 'expires_at', l.expires_at),
    'summary', jsonb_build_object(
      'prospects', (select count(*) from public.hy_prospects where venture = 'freight'),
      'new_week', (select count(*) from public.hy_prospects where venture = 'freight' and created_at > now() - interval '7 days'),
      'invited', (select count(*) from public.hy_prospects where venture = 'freight' and status in ('invited','interested','applied','member')),
      'interested', (select count(*) from public.hy_prospects where venture = 'freight' and status in ('interested','applied','member')),
      'applied', (select count(*) from public.hy_prospects where venture = 'freight' and status in ('applied','member')),
      'members', (select count(*) from public.hy_prospects where venture = 'freight' and status = 'member'),
      'applications', (select count(*) from public.hy_network_applications),
      'published', (select count(*) from public.hy_posts where venture = 'freight' and status = 'published'),
      'awaiting', (select count(*) from public.hy_posts where venture = 'freight' and status = 'draft')));
end $$;

create function public.hy_save_prospect(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare i bigint := nullif(p->>'id','')::bigint; n text := trim(coalesce(p->>'name',''));
  li text := trim(coalesce(p->>'linkedin_url','')); em text := lower(trim(coalesce(p->>'email','')));
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if char_length(n) not between 1 and 80 then raise exception 'Enter a name'; end if;
  if em <> '' and em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email does not look right'; end if;
  if li <> '' and li !~* '^https://([a-z0-9-]+\.)?linkedin\.com/' then raise exception 'The LinkedIn link must start with https://www.linkedin.com/'; end if;
  if i is null then
    insert into public.hy_prospects (name, company, title, linkedin_url, email, status, qualified, source, post_id, notes, last_contact, follow_up)
    values (n, left(trim(coalesce(p->>'company','')),100), left(trim(coalesce(p->>'title','')),80), li, em,
            coalesce(nullif(p->>'status',''),'identified'), coalesce((p->>'qualified')::boolean,false),
            coalesce(nullif(p->>'source',''),'manual'), nullif(p->>'post_id','')::bigint,
            left(coalesce(p->>'notes',''),1000), nullif(p->>'last_contact','')::date, nullif(p->>'follow_up','')::date)
    returning id into i;
  else
    update public.hy_prospects set name = n, company = left(trim(coalesce(p->>'company','')),100),
      title = left(trim(coalesce(p->>'title','')),80), linkedin_url = li, email = em,
      status = coalesce(nullif(p->>'status',''), status), qualified = coalesce((p->>'qualified')::boolean, qualified),
      post_id = nullif(p->>'post_id','')::bigint, notes = left(coalesce(p->>'notes',''),1000),
      last_contact = nullif(p->>'last_contact','')::date, follow_up = nullif(p->>'follow_up','')::date, updated_at = now()
     where id = i and venture = 'freight';
    if not found then raise exception 'That person was not found'; end if;
  end if;
  return i;
exception when unique_violation then
  raise exception 'Someone with that email or LinkedIn link is already on the list';
end $$;

-- CSV import: rows is a json array of {name, company, title, linkedin_url, email}. Duplicates are skipped.
create function public.hy_import_prospects(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; added int := 0; skipped int := 0;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 500 then raise exception 'Import up to 500 rows at a time'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    begin
      perform public.hy_save_prospect(jsonb_build_object('name', r->>'name', 'company', r->>'company', 'title', r->>'title',
        'linkedin_url', r->>'linkedin_url', 'email', r->>'email', 'source', 'csv'));
      added := added + 1;
    exception when others then skipped := skipped + 1;
    end;
  end loop;
  return jsonb_build_object('added', added, 'skipped', skipped);
end $$;

create function public.hy_delete_prospect(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_prospects where id = p_id and venture = 'freight';
end $$;

-- Creates or edits a post. Changing the text of an approved post sends it back to draft for re-approval.
create function public.hy_save_post(p_id bigint, p_category text, p_body text) returns bigint
language plpgsql security definer set search_path = '' as $$
declare b text := trim(coalesce(p_body,'')); i bigint;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if char_length(b) not between 1 and 3000 then raise exception 'A post needs 1 to 3,000 characters'; end if;
  if p_id is null then
    insert into public.hy_posts (category, body) values (coalesce(nullif(p_category,''),'education'), b) returning id into i;
  else
    update public.hy_posts set category = coalesce(nullif(p_category,''), category), body = b, updated_at = now(),
      status = case when status in ('approved','rejected','failed') then 'draft' else status end,
      approved_at = case when status in ('approved','rejected','failed') then null else approved_at end,
      approved_by = case when status in ('approved','rejected','failed') then null else approved_by end,
      scheduled_at = case when status in ('approved','rejected','failed') then null else scheduled_at end,
      attempts = 0, last_error = '', next_attempt_at = null
     where id = p_id and venture = 'freight' and status in ('draft','approved','rejected','failed') returning id into i;
    if i is null then raise exception 'This post can no longer be edited'; end if;
  end if;
  return i;
end $$;

-- approve (optionally with a time), schedule, unapprove, reject, retry, or record a manual publication.
create function public.hy_post_action(p_id bigint, p_action text, p_when timestamptz default null, p_url text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare who text := public.hy_owner(); s public.hy_posts;
begin
  if who is null then raise exception 'Not allowed'; end if;
  select * into s from public.hy_posts where id = p_id and venture = 'freight' for update;
  if not found then raise exception 'That post was not found'; end if;
  if p_action = 'approve' then
    if s.status not in ('draft','failed') then raise exception 'Only a draft can be approved'; end if;
    update public.hy_posts set status = 'approved', approved_at = now(), approved_by = who, scheduled_at = p_when,
      attempts = 0, last_error = '', next_attempt_at = null, updated_at = now() where id = p_id;
  elsif p_action = 'schedule' then
    if s.status <> 'approved' then raise exception 'Approve the post first'; end if;
    update public.hy_posts set scheduled_at = p_when, next_attempt_at = null, updated_at = now() where id = p_id;
  elsif p_action = 'unapprove' then
    if s.status <> 'approved' then raise exception 'This post is not waiting to publish'; end if;
    update public.hy_posts set status = 'draft', approved_at = null, approved_by = null, scheduled_at = null, updated_at = now() where id = p_id;
  elsif p_action = 'reject' then
    if s.status not in ('draft','approved','failed') then raise exception 'This post cannot be rejected now'; end if;
    update public.hy_posts set status = 'rejected', scheduled_at = null, updated_at = now() where id = p_id;
  elsif p_action = 'retry' then
    if s.status not in ('failed','publishing') then raise exception 'Only a failed post can be retried'; end if;
    update public.hy_posts set status = 'approved', attempts = 0, last_error = '', next_attempt_at = null,
      scheduled_at = coalesce(p_when, now()), updated_at = now() where id = p_id;
  elsif p_action = 'mark_published' then
    if s.status in ('published','rejected') then raise exception 'This post is already closed'; end if;
    if coalesce(p_url,'') <> '' and p_url !~* '^https://([a-z0-9-]+\.)?linkedin\.com/' then raise exception 'The post link must start with https://www.linkedin.com/'; end if;
    update public.hy_posts set status = 'published', method = 'manual', published_at = now(), linkedin_url = nullif(p_url,''),
      scheduled_at = null, last_error = '', updated_at = now() where id = p_id;
  else
    raise exception 'Unknown action';
  end if;
end $$;

-- ===== Server only (service key) =====

-- Takes approved posts that are due, one batch at a time, and marks them as being published.
create function public.hy_post_claim_due(p_limit int default 5) returns setof public.hy_posts
language sql security definer set search_path = '' as $$
  update public.hy_posts x set status = 'publishing', updated_at = now()
   where x.id in (select id from public.hy_posts
                   where status = 'approved' and scheduled_at is not null and scheduled_at <= now()
                     and (next_attempt_at is null or next_attempt_at <= now())
                   order by scheduled_at limit greatest(least(p_limit, 10), 1) for update skip locked)
  returning x.*
$$;

-- Takes one specific approved post right now (for "publish now"). Returns nothing if it is not available.
create function public.hy_post_claim_one(p_id bigint) returns setof public.hy_posts
language sql security definer set search_path = '' as $$
  update public.hy_posts set status = 'publishing', updated_at = now()
   where id = p_id and venture = 'freight' and status = 'approved' returning *
$$;

-- Records the outcome. A failure that may succeed later is retried with a growing delay, up to 5 tries.
create function public.hy_post_result(p_id bigint, p_ok boolean, p_urn text, p_url text, p_error text, p_retry boolean) returns text
language plpgsql security definer set search_path = '' as $$
declare s public.hy_posts; n int;
begin
  select * into s from public.hy_posts where id = p_id for update;
  if not found or s.status <> 'publishing' then return 'ignored'; end if;
  if p_ok then
    update public.hy_posts set status = 'published', method = 'api', published_at = now(), linkedin_urn = p_urn, linkedin_url = p_url,
      last_error = '', next_attempt_at = null, updated_at = now() where id = p_id;
    return 'published';
  end if;
  n := s.attempts + 1;
  if p_retry and n < 5 then
    update public.hy_posts set status = 'approved', attempts = n, last_error = left(coalesce(p_error,''),500),
      next_attempt_at = now() + (case n when 1 then interval '5 minutes' when 2 then interval '15 minutes'
                                        when 3 then interval '1 hour' else interval '4 hours' end), updated_at = now() where id = p_id;
    return 'retry';
  end if;
  update public.hy_posts set status = 'failed', attempts = n, last_error = left(coalesce(p_error,''),500),
    next_attempt_at = null, updated_at = now() where id = p_id;
  return 'failed';
end $$;

create function public.hy_linkedin_get() returns public.hy_linkedin
language sql stable security definer set search_path = '' as $$
  select * from public.hy_linkedin where venture = 'freight'
$$;

create function public.hy_linkedin_set(p_org text, p_token text, p_refresh text, p_expires timestamptz, p_by text) returns void
language sql security definer set search_path = '' as $$
  insert into public.hy_linkedin (venture, org_id, token_enc, refresh_enc, expires_at, connected_by, connected_at, warned_at)
  values ('freight', p_org, p_token, p_refresh, p_expires, p_by, now(), null)
  on conflict (venture) do update set org_id = excluded.org_id, token_enc = excluded.token_enc, refresh_enc = excluded.refresh_enc,
    expires_at = excluded.expires_at, connected_by = excluded.connected_by, connected_at = now(), warned_at = null
$$;

create function public.hy_linkedin_clear() returns void
language sql security definer set search_path = '' as $$
  delete from public.hy_linkedin where venture = 'freight'
$$;

create function public.hy_linkedin_warned() returns void
language sql security definer set search_path = '' as $$
  update public.hy_linkedin set warned_at = now() where venture = 'freight'
$$;

-- Who the owner is, for the server (checks the caller's own token).
create function public.hy_owner_check() returns text
language sql stable security definer set search_path = '' as $$
  select public.hy_owner()
$$;

revoke execute on function
  public.hy_owner(), public.hy_growth(), public.hy_save_prospect(jsonb), public.hy_import_prospects(jsonb),
  public.hy_delete_prospect(bigint), public.hy_save_post(bigint,text,text), public.hy_post_action(bigint,text,timestamptz,text),
  public.hy_post_claim_due(int), public.hy_post_claim_one(bigint), public.hy_post_result(bigint,boolean,text,text,text,boolean),
  public.hy_linkedin_get(), public.hy_linkedin_set(text,text,text,timestamptz,text), public.hy_linkedin_clear(),
  public.hy_linkedin_warned(), public.hy_owner_check()
from public, anon, authenticated;
grant execute on function
  public.hy_growth(), public.hy_save_prospect(jsonb), public.hy_import_prospects(jsonb), public.hy_delete_prospect(bigint),
  public.hy_save_post(bigint,text,text), public.hy_post_action(bigint,text,timestamptz,text), public.hy_owner_check()
to authenticated;
grant execute on function
  public.hy_post_claim_due(int), public.hy_post_claim_one(bigint), public.hy_post_result(bigint,boolean,text,text,text,boolean),
  public.hy_linkedin_get(), public.hy_linkedin_set(text,text,text,timestamptz,text), public.hy_linkedin_clear(), public.hy_linkedin_warned()
to service_role;
