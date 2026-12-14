-- The owner reads sign-ups inside the app, and teams add people with an invite link.
alter table public.hy_members add column is_owner boolean not null default false;
alter table public.hy_sessions add column invite_code text not null unique
  default substr(replace(gen_random_uuid()::text, '-', ''), 1, 20);

create or replace function public.hy_my_workspace() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('session', s.id, 'team', s.team_name, 'name', m.name, 'full', s.full_access,
    'days_left', greatest(0, 30 - floor(extract(epoch from now() - s.created_at) / 86400))::int,
    'invite', s.invite_code, 'owner', m.is_owner)
  from public.hy_members m join public.hy_sessions s on s.id = m.session_id
  where m.user_id = auth.uid()
$$;

create function public.hy_join_team(p_code text, p_name text) returns void
language plpgsql security definer set search_path = '' as $$
declare u uuid := auth.uid(); n text := trim(coalesce(p_name,'')); s uuid;
begin
  if not exists (select 1 from auth.users where id = u) then raise exception 'Sign in first'; end if;
  if char_length(n) not between 1 and 60 then raise exception 'Enter your name'; end if;
  select id into s from public.hy_sessions where invite_code = trim(coalesce(p_code,'')) and team_name is not null;
  if s is null then raise exception 'That invite link is not valid. Ask your teammate for a new one.'; end if;
  if exists (select 1 from public.hy_members where user_id = u) then return; end if;
  if (select count(*) from public.hy_members where session_id = s) >= 25 then
    raise exception 'That team is full';
  end if;
  insert into public.hy_members (user_id, session_id, name) values (u, s, n);
end $$;

create function public.hy_list_requests() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.hy_members where user_id = auth.uid() and is_owner) then
    raise exception 'Not allowed';
  end if;
  return coalesce((select jsonb_agg(to_jsonb(r) order by r.id desc)
    from (select * from public.hy_requests order by id desc limit 200) r), '[]');
end $$;

revoke execute on function public.hy_join_team(text,text), public.hy_list_requests() from public, anon, authenticated;
grant execute on function public.hy_join_team(text,text), public.hy_list_requests() to authenticated;
