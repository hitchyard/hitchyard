-- Own loads, and a spending cap for AI document reading.
create table public.hy_ai_reads (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.hy_sessions(id),
  at timestamptz not null default now()
);
create index on public.hy_ai_reads (session_id);
create index on public.hy_ai_reads (at);
alter table public.hy_ai_reads enable row level security;
revoke all on public.hy_ai_reads from anon, authenticated;

create function public.hy_add_load(p_session uuid, p_ref text, p_lane text, p_carrier text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r text := upper(trim(coalesce(p_ref,''))); ln text := trim(coalesce(p_lane,'')); c text := trim(coalesce(p_carrier,''));
begin
  perform 1 from public.hy_sessions where id = p_session for update;
  if not found then raise exception 'Unknown demo session'; end if;
  if r !~ '^[A-Z0-9][A-Z0-9-]{0,19}$' then raise exception 'Load number: up to 20 letters, numbers or dashes'; end if;
  if char_length(ln) not between 1 and 80 or char_length(c) not between 1 and 60 then
    raise exception 'Enter a lane (80 characters at most) and a carrier (60 at most)';
  end if;
  if (select count(*) from public.hy_loads where session_id = p_session) >= 20 then
    raise exception 'This demo is limited to 20 loads';
  end if;
  if exists (select 1 from public.hy_loads where session_id = p_session and ref = r) then
    raise exception 'That load number already exists';
  end if;
  insert into public.hy_loads (session_id, ref, lane, carrier) values (p_session, r, ln, c);
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  values (p_session, r, 'Reviewer', 'Added load', ln || ' · ' || c);
  return public.hy_board(p_session);
end $$;

-- Called only by the read-document server function, before it spends money.
create function public.hy_claim_ai_read(p_session uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform pg_advisory_xact_lock(724001);
  if not exists (select 1 from public.hy_sessions where id = p_session) then
    raise exception 'Unknown demo session';
  end if;
  if (select count(*) from public.hy_ai_reads where session_id = p_session) >= 15 then
    raise exception 'This demo has used its 15 file reads';
  end if;
  if (select count(*) from public.hy_ai_reads where at > now() - interval '1 day') >= 50 then
    raise exception 'File reading has reached today''s limit';
  end if;
  insert into public.hy_ai_reads (session_id) values (p_session);
end $$;

revoke execute on function public.hy_add_load(uuid,text,text,text), public.hy_claim_ai_read(uuid)
  from public, anon, authenticated;
grant execute on function public.hy_add_load(uuid,text,text,text) to anon, authenticated;
grant execute on function public.hy_claim_ai_read(uuid) to service_role;
