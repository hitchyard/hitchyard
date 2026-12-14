-- Team sign-in. A workspace with a team name is private to its members.
-- Demo workspaces (no team name) keep working without an account.
alter table public.hy_sessions add column team_name text unique;

create table public.hy_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  session_id uuid not null references public.hy_sessions(id),
  name text not null check (char_length(name) between 1 and 60)
);
alter table public.hy_members enable row level security;
revoke all on public.hy_members from anon, authenticated;

create function public.hy_can_use(p_session uuid) returns boolean
language sql stable set search_path = '' as $$
  select exists (select 1 from public.hy_sessions s where s.id = p_session
    and (s.team_name is null
         or exists (select 1 from public.hy_members m where m.session_id = s.id and m.user_id = auth.uid())))
$$;

-- The signed-in person's name in this workspace, or null in a demo.
create function public.hy_member_name(p_session uuid) returns text
language sql stable set search_path = '' as $$
  select name from public.hy_members where session_id = p_session and user_id = auth.uid()
$$;

create function public.hy_my_workspace() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('session', s.id, 'team', s.team_name, 'name', m.name)
  from public.hy_members m join public.hy_sessions s on s.id = m.session_id
  where m.user_id = auth.uid()
$$;

-- Run by the owner in the SQL editor after creating the person under Authentication.
-- Not callable from the website.
create function public.hy_add_member(p_email text, p_team text, p_name text) returns text
language plpgsql set search_path = '' as $$
declare u uuid; s uuid;
begin
  select id into u from auth.users where lower(email) = lower(trim(p_email));
  if u is null then raise exception 'No account for %. Create it under Authentication first.', p_email; end if;
  if coalesce(trim(p_team), '') = '' then raise exception 'Give the team a name'; end if;
  insert into public.hy_sessions (team_name) values (trim(p_team))
    on conflict (team_name) do nothing;
  select id into s from public.hy_sessions where team_name = trim(p_team);
  insert into public.hy_members (user_id, session_id, name) values (u, s, trim(p_name))
    on conflict (user_id) do update set session_id = excluded.session_id, name = excluded.name;
  return format('%s can now sign in to %s', p_email, trim(p_team));
end $$;

create or replace function public.hy_get_board(p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown demo session'; end if;
  return public.hy_board(p_session);
end $$;

create or replace function public.hy_add_document(p_session uuid, p_load_id bigint, p_doc_type text, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r text; who text;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown demo session'; end if;
  select ref into r from public.hy_loads where id = p_load_id and session_id = p_session for update;
  if not found then raise exception 'Unknown load'; end if;
  if (select count(*) from public.hy_documents where load_id = p_load_id) >= 20 then
    raise exception 'This load already has 20 documents';
  end if;
  if coalesce(trim(p_body), '') = '' or char_length(p_body) > 4000 then
    raise exception 'Document text must be 1 to 4000 characters';
  end if;
  who := public.hy_member_name(p_session);
  if who is not null then
    insert into public.hy_audit (session_id, load_ref, actor, action, detail)
    values (p_session, r, who, 'Added ' || replace(p_doc_type, '_', ' '), 'Entered by a team member');
  end if;
  perform public.hy_ingest(p_load_id, p_doc_type, p_body);
  return public.hy_board(p_session);
end $$;

create or replace function public.hy_decide(p_session uuid, p_exception_id bigint, p_decision text, p_name text, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; who text; why text := trim(coalesce(p_note,''));
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown demo session'; end if;
  -- A signed-in person is recorded under their account name, whatever was sent.
  who := coalesce(public.hy_member_name(p_session), trim(coalesce(p_name,'')));
  if p_decision is null or p_decision not in ('approved','rejected') then raise exception 'Decision must be approved or rejected'; end if;
  if char_length(who) not between 1 and 60 then raise exception 'Enter your name (60 characters at most)'; end if;
  if char_length(why) > 500 then raise exception 'Note must be 500 characters or fewer'; end if;
  if p_decision = 'rejected' and why = '' then raise exception 'Say why you are rejecting'; end if;
  update public.hy_exceptions e
     set status = p_decision, decided_by = who, decision_note = why, decided_at = now()
    from public.hy_loads l
   where e.id = p_exception_id and l.id = e.load_id and l.session_id = p_session and e.status = 'open'
  returning e.title, e.recommendation, l.ref into r;
  if not found then raise exception 'That exception is not open'; end if;
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  values (p_session, r.ref, who, initcap(p_decision) || ': ' || r.title,
          case when why = '' then r.recommendation else why end);
  return public.hy_board(p_session);
end $$;

create or replace function public.hy_add_load(p_session uuid, p_ref text, p_lane text, p_carrier text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r text := upper(trim(coalesce(p_ref,''))); ln text := trim(coalesce(p_lane,'')); c text := trim(coalesce(p_carrier,''));
  team text; most int;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown demo session'; end if;
  select team_name into team from public.hy_sessions where id = p_session for update;
  most := case when team is null then 20 else 500 end;
  if r !~ '^[A-Z0-9][A-Z0-9-]{0,19}$' then raise exception 'Load number: up to 20 letters, numbers or dashes'; end if;
  if char_length(ln) not between 1 and 80 or char_length(c) not between 1 and 60 then
    raise exception 'Enter a lane (80 characters at most) and a carrier (60 at most)';
  end if;
  if (select count(*) from public.hy_loads where session_id = p_session) >= most then
    raise exception 'This workspace is limited to % loads', most;
  end if;
  if exists (select 1 from public.hy_loads where session_id = p_session and ref = r) then
    raise exception 'That load number already exists';
  end if;
  insert into public.hy_loads (session_id, ref, lane, carrier) values (p_session, r, ln, c);
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  values (p_session, r, coalesce(public.hy_member_name(p_session), 'Reviewer'), 'Added load', ln || ' · ' || c);
  return public.hy_board(p_session);
end $$;

revoke execute on function
  public.hy_can_use(uuid), public.hy_member_name(uuid), public.hy_my_workspace(),
  public.hy_add_member(text,text,text)
from public, anon, authenticated;
grant execute on function public.hy_my_workspace() to authenticated;
-- The paid file reader is gone, so the website no longer needs this.
revoke execute on function public.hy_claim_ai_read(uuid) from anon;
