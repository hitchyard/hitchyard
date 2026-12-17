-- Growth Engine, part 2: the full prospect CRM, activity history, roundtable registration and attendance,
-- feedback, engagement numbers and the marketing dashboard. Owner-only except the public registration and
-- feedback functions at the end. Run after 20261224 (growth), 20261225 (discovery) and 20261226 (follow-ups).

-- ===== Prospect fields =====
alter table public.hy_prospects
  add column industry text not null default '' check (char_length(industry) <= 60),
  add column business_size text not null default 'unknown' check (business_size in ('unknown','solo','2-5','6-20','21-50','50+')),
  add column priority smallint not null default 2 check (priority between 1 and 3),
  add column product_interest text not null default 'unknown' check (product_interest in ('unknown','no','maybe','yes')),
  add column discovery_status text not null default 'none' check (discovery_status in ('none','scheduled','completed')),
  add column community_status text not null default 'none' check (community_status in ('none','registered','confirmed','attended')),
  add column application_id bigint references public.hy_network_applications(id) on delete set null;
update public.hy_prospects p set application_id = a.id
  from public.hy_network_applications a where lower(a.email) = lower(p.email) and p.email <> '';

-- ===== Activity history =====
create table public.hy_activity (
  id bigint generated always as identity primary key,
  prospect_id bigint not null references public.hy_prospects(id) on delete cascade,
  kind text not null check (kind in ('created','note','status','email','call','application','registration','attendance','interview','post')),
  note text not null default '' check (char_length(note) <= 500),
  at timestamptz not null default now()
);
create index on public.hy_activity (prospect_id, at desc);
alter table public.hy_activity enable row level security;
revoke all on public.hy_activity from anon, authenticated;

create function public.hy_prospect_changes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    insert into public.hy_activity(prospect_id, kind, note) values (new.id, 'created', 'Added (' || new.source || ')');
  else
    if new.status is distinct from old.status then
      insert into public.hy_activity(prospect_id, kind, note) values (new.id, 'status', 'Status: ' || old.status || ' to ' || new.status);
    end if;
    if new.community_status is distinct from old.community_status and new.community_status <> 'none' then
      insert into public.hy_activity(prospect_id, kind, note)
      values (new.id, case when new.community_status = 'attended' then 'attendance' else 'registration' end, 'Roundtable: ' || new.community_status);
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.hy_prospect_changes() from public, anon, authenticated;
create trigger hy_prospect_history after insert or update on public.hy_prospects
  for each row execute function public.hy_prospect_changes();

-- Applications link to the prospect and show in its history.
create or replace function public.hy_application_to_prospect() returns trigger
language plpgsql security definer set search_path = '' as $$
declare pid bigint;
begin
  insert into public.hy_prospects (venture, name, company, title, email, status, source, notes, qualified, application_id)
  values ('freight', left(new.name, 80), left(new.company, 100), left(new.role, 80), left(new.email, 120),
          'applied', 'application', left('Applied to the Ops Desk: ' || new.challenge, 1000), true, new.id)
  on conflict (venture, lower(email)) where email <> ''
  do update set status = case when public.hy_prospects.status = 'member' then 'member' else 'applied' end,
                application_id = new.id, updated_at = now()
  returning id into pid;
  insert into public.hy_activity(prospect_id, kind, note) values (pid, 'application', left('Applied. Biggest challenge: ' || new.challenge, 500));
  return new;
exception when others then
  return new;
end $$;

create function public.hy_log_activity(p_prospect bigint, p_kind text, p_note text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_kind not in ('note','email','call') then raise exception 'Choose note, email or call'; end if;
  if char_length(trim(coalesce(p_note,''))) not between 1 and 500 then raise exception 'Write a short note (up to 500 characters)'; end if;
  insert into public.hy_activity(prospect_id, kind, note) values (p_prospect, p_kind, trim(p_note));
  if p_kind in ('email','call') then update public.hy_prospects set last_contact = current_date, updated_at = now() where id = p_prospect; end if;
end $$;

create function public.hy_prospect_history(p_id bigint) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.at desc, a.id desc) from (select * from public.hy_activity where prospect_id = p_id limit 60) a), '[]');
end $$;

-- ===== Save and import prospects with the full set of fields =====
create or replace function public.hy_save_prospect(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare i bigint := nullif(p->>'id','')::bigint; n text := trim(coalesce(p->>'name',''));
  li text := trim(coalesce(p->>'linkedin_url','')); em text := lower(trim(coalesce(p->>'email','')));
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if char_length(n) not between 1 and 80 then raise exception 'Enter a name'; end if;
  if em <> '' and em !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'That email does not look right'; end if;
  if li <> '' and li !~* '^https://([a-z0-9-]+\.)?linkedin\.com/' then raise exception 'The LinkedIn link must start with https://www.linkedin.com/'; end if;
  if i is null then
    insert into public.hy_prospects (name, company, title, linkedin_url, email, status, qualified, source, post_id, notes, last_contact, follow_up,
      industry, business_size, priority, product_interest, discovery_status)
    values (n, left(trim(coalesce(p->>'company','')),100), left(trim(coalesce(p->>'title','')),80), li, em,
            coalesce(nullif(p->>'status',''),'identified'), coalesce((p->>'qualified')::boolean,false),
            coalesce(nullif(p->>'source',''),'manual'), nullif(p->>'post_id','')::bigint,
            left(coalesce(p->>'notes',''),1000), nullif(p->>'last_contact','')::date, nullif(p->>'follow_up','')::date,
            left(trim(coalesce(p->>'industry','')),60), coalesce(nullif(p->>'business_size',''),'unknown'), coalesce(nullif(p->>'priority','')::smallint, 2),
            coalesce(nullif(p->>'product_interest',''),'unknown'), coalesce(nullif(p->>'discovery_status',''),'none'))
    returning id into i;
  else
    update public.hy_prospects set name = n, company = left(trim(coalesce(p->>'company','')),100),
      title = left(trim(coalesce(p->>'title','')),80), linkedin_url = li, email = em,
      status = coalesce(nullif(p->>'status',''), status), qualified = coalesce((p->>'qualified')::boolean, qualified),
      post_id = nullif(p->>'post_id','')::bigint, notes = left(coalesce(p->>'notes',''),1000),
      last_contact = nullif(p->>'last_contact','')::date, follow_up = nullif(p->>'follow_up','')::date,
      industry = left(trim(coalesce(p->>'industry', industry)),60), business_size = coalesce(nullif(p->>'business_size',''), business_size),
      priority = coalesce(nullif(p->>'priority','')::smallint, priority), product_interest = coalesce(nullif(p->>'product_interest',''), product_interest),
      discovery_status = coalesce(nullif(p->>'discovery_status',''), discovery_status), updated_at = now()
     where id = i and venture = 'freight';
    if not found then raise exception 'That person was not found'; end if;
  end if;
  return i;
exception when unique_violation then
  raise exception 'Someone with that email or LinkedIn link is already on the list';
end $$;

create or replace function public.hy_import_prospects(p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb; added int := 0; skipped int := 0;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) > 500 then raise exception 'Import up to 500 rows at a time'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    begin
      perform public.hy_save_prospect(jsonb_build_object('name', r->>'name', 'company', r->>'company', 'title', r->>'title',
        'linkedin_url', r->>'linkedin_url', 'email', r->>'email', 'industry', r->>'industry',
        'business_size', r->>'business_size', 'source', 'csv'));
      added := added + 1;
    exception when others then skipped := skipped + 1;
    end;
  end loop;
  return jsonb_build_object('added', added, 'skipped', skipped);
end $$;

-- An interview updates its prospect: discovery done, product interest recorded, and a line in the history.
create function public.hy_interview_to_prospect() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.prospect_id is not null then
    update public.hy_prospects set discovery_status = 'completed', last_contact = new.interviewed_on,
      product_interest = case when new.test_interest <> 'unknown' then new.test_interest else product_interest end, updated_at = now()
     where id = new.prospect_id;
    if tg_op = 'INSERT' then
      insert into public.hy_activity(prospect_id, kind, note) values (new.prospect_id, 'interview', 'Customer interview on ' || new.interviewed_on);
    end if;
  end if;
  return new;
end $$;
revoke execute on function public.hy_interview_to_prospect() from public, anon, authenticated;
create trigger hy_interview_links after insert or update on public.hy_interviews
  for each row execute function public.hy_interview_to_prospect();

-- ===== Social engagement, typed in from LinkedIn's analytics =====
alter table public.hy_posts
  add column impressions int not null default 0 check (impressions >= 0),
  add column reactions int not null default 0 check (reactions >= 0),
  add column comments int not null default 0 check (comments >= 0),
  add column shares int not null default 0 check (shares >= 0);

create function public.hy_post_engagement(p_id bigint, p_impressions int, p_reactions int, p_comments int, p_shares int) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if least(p_impressions, p_reactions, p_comments, p_shares) < 0 then raise exception 'Use zero or more'; end if;
  update public.hy_posts set impressions = p_impressions, reactions = p_reactions, comments = p_comments, shares = p_shares, updated_at = now()
   where id = p_id and venture = 'freight' and status = 'published';
  if not found then raise exception 'Only published posts have engagement'; end if;
end $$;

-- ===== Roundtables =====
create table public.hy_roundtables (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  title text not null check (char_length(title) between 1 and 120),
  starts_at timestamptz not null,
  link text not null default '' check (char_length(link) <= 300),
  notes text not null default '' check (char_length(notes) <= 1000),
  status text not null default 'scheduled' check (status in ('scheduled','done','cancelled')),
  created_at timestamptz not null default now()
);
create table public.hy_registrations (
  id bigint generated always as identity primary key,
  roundtable_id bigint not null references public.hy_roundtables(id) on delete cascade,
  prospect_id bigint references public.hy_prospects(id) on delete set null,
  name text not null, email text not null,
  status text not null default 'registered' check (status in ('registered','confirmed','attended','no_show','cancelled')),
  token uuid not null default gen_random_uuid(),
  feedback_rating smallint check (feedback_rating between 1 and 5),
  feedback text not null default '' check (char_length(feedback) <= 1000),
  confirmation_sent_at timestamptz, reminder_sent_at timestamptz, followup_sent_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index on public.hy_registrations (roundtable_id, lower(email));
create unique index on public.hy_registrations (token);
alter table public.hy_roundtables enable row level security;
alter table public.hy_registrations enable row level security;
revoke all on public.hy_roundtables, public.hy_registrations from anon, authenticated;

create function public.hy_registration_changes() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.prospect_id is not null and (tg_op = 'INSERT' or new.status is distinct from old.status) then
    update public.hy_prospects set updated_at = now(),
      community_status = case new.status when 'attended' then 'attended' when 'confirmed' then 'confirmed' when 'cancelled' then 'none' else 'registered' end,
      last_contact = case when new.status = 'attended' then current_date else last_contact end
     where id = new.prospect_id
       and not (community_status = 'attended' and new.status in ('registered','confirmed','no_show'));
  end if;
  return new;
end $$;
revoke execute on function public.hy_registration_changes() from public, anon, authenticated;
create trigger hy_registration_links after insert or update on public.hy_registrations
  for each row execute function public.hy_registration_changes();

create function public.hy_roundtables() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'title', r.title, 'starts_at', r.starts_at, 'link', r.link, 'notes', r.notes,
      'status', r.status, 'registrations', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'status', g.status,
        'prospect_id', g.prospect_id, 'rating', g.feedback_rating, 'feedback', g.feedback) order by g.id) from public.hy_registrations g where g.roundtable_id = r.id), '[]'))
    order by r.starts_at desc) from public.hy_roundtables r where r.venture = 'freight'), '[]');
end $$;

create function public.hy_save_roundtable(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare i bigint := nullif(p->>'id','')::bigint;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if char_length(trim(coalesce(p->>'title',''))) not between 1 and 120 then raise exception 'Enter a title'; end if;
  if nullif(p->>'starts_at','') is null then raise exception 'Choose the date and time'; end if;
  if i is null then
    insert into public.hy_roundtables(title, starts_at, link, notes) values (trim(p->>'title'), (p->>'starts_at')::timestamptz,
      left(trim(coalesce(p->>'link','')),300), left(coalesce(p->>'notes',''),1000)) returning id into i;
  else
    update public.hy_roundtables set title = trim(p->>'title'), starts_at = (p->>'starts_at')::timestamptz, link = left(trim(coalesce(p->>'link','')),300),
      notes = left(coalesce(p->>'notes',''),1000), status = coalesce(nullif(p->>'status',''), status) where id = i and venture = 'freight';
    if not found then raise exception 'That roundtable was not found'; end if;
  end if;
  return i;
end $$;

create function public.hy_set_registration(p_id bigint, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  update public.hy_registrations set status = p_status where id = p_id;
  if not found then raise exception 'That registration was not found'; end if;
end $$;

create function public.hy_delete_roundtable(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_roundtables where id = p_id and venture = 'freight';
end $$;

-- ===== The dashboard =====
create function public.hy_dashboard() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object(
    'prospects', (select count(*) from public.hy_prospects where venture = 'freight'),
    'new_week', (select count(*) from public.hy_prospects where venture = 'freight' and created_at > now() - interval '7 days'),
    'invited', (select count(*) from public.hy_prospects where venture = 'freight' and (status in ('invited','interested','applied','member') or community_status <> 'none')),
    'interested', (select count(*) from public.hy_prospects where venture = 'freight' and status in ('interested','applied','member')),
    'registrations', (select count(*) from public.hy_registrations where status <> 'cancelled'),
    'members', (select count(*) from public.hy_prospects where venture = 'freight' and status = 'member'),
    'attended', (select count(*) from public.hy_registrations where status = 'attended'),
    'interviews', (select count(*) from public.hy_interviews where venture = 'freight'),
    'testing', (select count(*) from public.hy_prospects where venture = 'freight' and product_interest = 'yes' and status <> 'not_interested'),
    'published', (select count(*) from public.hy_posts where venture = 'freight' and status = 'published'),
    'engagement', (select coalesce(sum(reactions + comments + shares), 0) from public.hy_posts where venture = 'freight' and status = 'published'),
    'impressions', (select coalesce(sum(impressions), 0) from public.hy_posts where venture = 'freight' and status = 'published'),
    'feedback', (select round(avg(feedback_rating), 1) from public.hy_registrations where feedback_rating is not null));
end $$;

-- ===== Public: register for the next roundtable (also applies to the Ops Desk) and leave feedback =====
create function public.hy_register_roundtable(p_name text, p_email text, p_company text, p_role text, p_challenge text,
  p_website text default '', p_details text default '') returns jsonb
language plpgsql security definer set search_path = '' as $$
declare is_new boolean; e text := lower(trim(coalesce(p_email,''))); rt public.hy_roundtables; pid bigint; reg public.hy_registrations; again boolean := false;
begin
  if coalesce(p_website,'') <> '' then return jsonb_build_object('ok', true); end if;
  is_new := public.hy_apply_network(p_name, p_email, p_company, p_role, p_challenge, p_website, p_details);
  select id into pid from public.hy_prospects where venture = 'freight' and lower(email) = e;
  select * into rt from public.hy_roundtables where venture = 'freight' and status = 'scheduled' and starts_at > now() order by starts_at limit 1;
  if rt.id is null then return jsonb_build_object('ok', true, 'new_application', is_new, 'registered', false); end if;
  select * into reg from public.hy_registrations where roundtable_id = rt.id and lower(email) = e;
  if reg.id is null then
    insert into public.hy_registrations(roundtable_id, prospect_id, name, email) values (rt.id, pid, left(trim(p_name),80), e) returning * into reg;
  else again := true; end if;
  return jsonb_build_object('ok', true, 'new_application', is_new, 'registered', true, 'already', again, 'token', reg.token,
    'roundtable', jsonb_build_object('title', rt.title, 'starts_at', rt.starts_at, 'link', rt.link), 'name', reg.name);
end $$;

create function public.hy_submit_feedback(p_token uuid, p_rating int, p_text text default '') returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if p_rating not between 1 and 5 then raise exception 'Choose a rating from 1 to 5'; end if;
  if char_length(coalesce(p_text,'')) > 1000 then raise exception 'Keep feedback to 1000 characters'; end if;
  update public.hy_registrations set feedback_rating = p_rating, feedback = trim(coalesce(p_text,'')) where token = p_token;
  return found;
end $$;

-- ===== Service only: emails that are due (reminders the day before, thanks after the meeting) =====
create function public.hy_roundtable_mail_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'reminders', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'starts_at', r.starts_at, 'link', r.link))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'scheduled' and r.starts_at > now() and r.starts_at < now() + interval '26 hours'
        and g.status in ('registered','confirmed') and g.reminder_sent_at is null), '[]'),
    'followups', coalesce((select jsonb_agg(jsonb_build_object('id', g.id, 'name', g.name, 'email', g.email, 'title', r.title, 'status', g.status, 'token', g.token))
       from public.hy_registrations g join public.hy_roundtables r on r.id = g.roundtable_id
      where r.status = 'done' and g.status in ('attended','no_show') and g.followup_sent_at is null), '[]'))
$$;
create function public.hy_registration_mark(p_ids bigint[], p_kind text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if p_kind = 'reminder' then update public.hy_registrations set reminder_sent_at = now() where id = any(p_ids);
  elsif p_kind = 'followup' then update public.hy_registrations set followup_sent_at = now() where id = any(p_ids);
  elsif p_kind = 'confirmation' then update public.hy_registrations set confirmation_sent_at = now() where id = any(p_ids);
  else raise exception 'Unknown kind'; end if;
end $$;
create function public.hy_registration_id(p_token uuid) returns bigint
language sql stable security definer set search_path = '' as $$ select id from public.hy_registrations where token = p_token $$;

-- ===== Permissions =====
revoke execute on function
  public.hy_log_activity(bigint,text,text), public.hy_prospect_history(bigint), public.hy_post_engagement(bigint,int,int,int,int),
  public.hy_roundtables(), public.hy_save_roundtable(jsonb), public.hy_set_registration(bigint,text), public.hy_delete_roundtable(bigint),
  public.hy_dashboard(), public.hy_register_roundtable(text,text,text,text,text,text,text), public.hy_submit_feedback(uuid,int,text),
  public.hy_roundtable_mail_due(), public.hy_registration_mark(bigint[],text), public.hy_registration_id(uuid),
  public.hy_save_prospect(jsonb), public.hy_import_prospects(jsonb)
from public, anon, authenticated;
grant execute on function
  public.hy_log_activity(bigint,text,text), public.hy_prospect_history(bigint), public.hy_post_engagement(bigint,int,int,int,int),
  public.hy_roundtables(), public.hy_save_roundtable(jsonb), public.hy_set_registration(bigint,text), public.hy_delete_roundtable(bigint),
  public.hy_dashboard(), public.hy_save_prospect(jsonb), public.hy_import_prospects(jsonb) to authenticated;
grant execute on function public.hy_register_roundtable(text,text,text,text,text,text,text), public.hy_submit_feedback(uuid,int,text) to anon, authenticated;
grant execute on function public.hy_roundtable_mail_due(), public.hy_registration_mark(bigint[],text), public.hy_registration_id(uuid) to service_role;


-- The next roundtable, for the public page.
create function public.hy_next_roundtable() returns jsonb
language sql stable security definer set search_path = '' as $$
  select (select jsonb_build_object('title', title, 'starts_at', starts_at) from public.hy_roundtables
           where venture = 'freight' and status = 'scheduled' and starts_at > now() order by starts_at limit 1)
$$;
revoke execute on function public.hy_next_roundtable() from public, anon, authenticated;
grant execute on function public.hy_next_roundtable() to anon, authenticated;

-- Reminders and follow-ups are checked every 15 minutes (where pg_cron and pg_net exist).
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and exists (select 1 from pg_extension where extname = 'pg_net') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'hy-roundtable-mail';
    perform cron.schedule('hy-roundtable-mail', '*/15 * * * *', $job$select net.http_get(url := 'https://hitchyard.com/api/roundtable-mail')$job$);
  end if;
end $$;
