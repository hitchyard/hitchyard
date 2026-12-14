-- No public demo. People create an account, get their own pilot workspace at once,
-- and can sign up for full access from inside the app. Billing happens outside the app.
create table public.hy_requests (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  kind text not null check (kind in ('pilot','full')),
  company text not null,
  name text not null,
  email text not null,
  loads_per_month int,
  note text not null default ''
);
alter table public.hy_requests enable row level security;
revoke all on public.hy_requests from anon, authenticated;
alter table public.hy_sessions add column full_access boolean not null default false;

-- Called right after sign-up. Always makes a new, empty workspace: a company name
-- typed by a stranger must never open an existing team.
create function public.hy_join(p_company text, p_name text, p_loads int default null, p_note text default '')
returns void language plpgsql security definer set search_path = '' as $$
declare c text := trim(coalesce(p_company,'')); n text := trim(coalesce(p_name,'')); t text := trim(coalesce(p_note,''));
  u uuid := auth.uid(); e text; team text; s uuid;
begin
  select email into e from auth.users where id = u;
  if e is null then raise exception 'Sign in first'; end if;
  if char_length(c) not between 1 and 80 or char_length(n) not between 1 and 60 then
    raise exception 'Enter your company and your name';
  end if;
  if p_loads is not null and p_loads not between 0 and 1000000 then raise exception 'Check the number of loads'; end if;
  if char_length(t) > 500 then raise exception 'Keep the note to 500 characters'; end if;
  perform pg_advisory_xact_lock(724002);
  if exists (select 1 from public.hy_members where user_id = u) then return; end if;
  if (select count(*) from public.hy_requests where kind = 'pilot' and at > now() - interval '1 hour') >= 30 then
    raise exception 'Sign-ups are busy. Please try again in an hour.';
  end if;
  team := c;
  while exists (select 1 from public.hy_sessions where team_name = team) loop
    team := c || ' #' || substr(gen_random_uuid()::text, 1, 4);
  end loop;
  insert into public.hy_sessions (team_name) values (team) returning id into s;
  insert into public.hy_members (user_id, session_id, name) values (u, s, n);
  insert into public.hy_requests (kind, company, name, email, loads_per_month, note) values ('pilot', team, n, e, p_loads, t);
end $$;

create function public.hy_sign_up_full() returns void
language plpgsql security definer set search_path = '' as $$
declare r record;
begin
  select s.id, s.team_name as team, s.full_access, m.name, u.email into r
    from public.hy_members m
    join public.hy_sessions s on s.id = m.session_id
    join auth.users u on u.id = m.user_id
   where m.user_id = auth.uid()
     for update of s;
  if not found then raise exception 'Sign in first'; end if;
  if r.full_access then return; end if;
  update public.hy_sessions set full_access = true where id = r.id;
  insert into public.hy_requests (kind, company, name, email) values ('full', r.team, r.name, r.email);
end $$;

create or replace function public.hy_my_workspace() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('session', s.id, 'team', s.team_name, 'name', m.name, 'full', s.full_access,
    'days_left', greatest(0, 30 - floor(extract(epoch from now() - s.created_at) / 86400))::int)
  from public.hy_members m join public.hy_sessions s on s.id = m.session_id
  where m.user_id = auth.uid()
$$;

-- Only members can open a workspace now.
create or replace function public.hy_can_use(p_session uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from public.hy_members m where m.session_id = p_session and m.user_id = auth.uid())
$$;

revoke execute on function public.hy_join(text,text,int,text), public.hy_sign_up_full() from public, anon, authenticated;
grant execute on function public.hy_join(text,text,int,text), public.hy_sign_up_full() to authenticated;
revoke execute on function
  public.hy_start_demo(), public.hy_get_board(uuid), public.hy_add_document(uuid,bigint,text,text),
  public.hy_decide(uuid,bigint,text,text,text), public.hy_add_load(uuid,text,text,text)
from anon;
revoke execute on function public.hy_start_demo() from authenticated;
