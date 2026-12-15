-- Email intake. Each team has a private address. Attachments sent to it wait here
-- until a team member opens one: it is read in their browser, they check the fields
-- and file it on a load, and the stored copy of the file is deleted.
alter table public.hy_sessions add column intake_code text not null unique
  default substr(replace(gen_random_uuid()::text, '-', ''), 1, 16);

create table public.hy_inbox (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.hy_sessions(id),
  email_id text not null check (char_length(email_id) <= 100),
  attachment_id text not null check (char_length(attachment_id) <= 100),
  sender text not null default '',
  subject text not null default '',
  filename text not null default '',
  content_type text not null default '',
  data bytea,
  status text not null default 'waiting' check (status in ('waiting','filed','discarded')),
  received_at timestamptz not null default now(),
  unique (session_id, email_id, attachment_id)
);
create index on public.hy_inbox (session_id, status, id);
alter table public.hy_inbox enable row level security;
revoke all on public.hy_inbox from anon, authenticated;

-- The next two are called only by the receive-email server function.
create function public.hy_intake_known(p_codes text[]) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.hy_sessions where intake_code = any(p_codes) and team_name is not null)
$$;

-- Returns how many teams kept it. A null file is a notice (Gmail's forwarding code).
create function public.hy_receive_email(p_codes text[], p_email_id text, p_attachment_id text,
  p_sender text, p_subject text, p_filename text, p_type text, p_data text)
returns int language plpgsql security definer set search_path = '' as $$
declare s uuid; bytes bytea := decode(p_data, 'base64'); n int := 0; added int;
begin
  if bytes is not null and (p_type not in ('application/pdf','image/png','image/jpeg')
      or octet_length(bytes) not between 1 and 10 * 1024 * 1024) then
    raise exception 'Unsupported file';
  end if;
  perform pg_advisory_xact_lock(724003);
  for s in select id from public.hy_sessions where intake_code = any(p_codes) and team_name is not null limit 3 loop
    -- Keep the free database from filling up.
    continue when (select count(*) from public.hy_inbox where session_id = s and status = 'waiting') >= 100;
    continue when (select count(*) from public.hy_inbox where session_id = s and received_at > now() - interval '1 day') >= 200;
    continue when coalesce((select sum(octet_length(data)) from public.hy_inbox), 0) + coalesce(octet_length(bytes), 0) > 200 * 1024 * 1024;
    insert into public.hy_inbox (session_id, email_id, attachment_id, sender, subject, filename, content_type, data)
    values (s, p_email_id, p_attachment_id, left(coalesce(p_sender,''), 200), left(coalesce(p_subject,''), 300),
            left(coalesce(p_filename,''), 200), coalesce(p_type,''), bytes)
    on conflict (session_id, email_id, attachment_id) do nothing;
    get diagnostics added = row_count;
    n := n + added;
  end loop;
  return n;
end $$;

create function public.hy_list_inbox(p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'sender', sender, 'subject', subject,
      'filename', filename, 'type', content_type, 'has_file', data is not null, 'at', received_at) order by id)
    from public.hy_inbox where session_id = p_session and status = 'waiting'), '[]');
end $$;

create function public.hy_inbox_file(p_session uuid, p_id bigint) returns text
language plpgsql security definer set search_path = '' as $$
declare bytes bytea;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  select data into bytes from public.hy_inbox where id = p_id and session_id = p_session and status = 'waiting';
  if bytes is null then raise exception 'That file is no longer waiting'; end if;
  return encode(bytes, 'base64');
end $$;

-- Adds the checked fields to a load and deletes the file, both or neither.
create function public.hy_file_inbox(p_session uuid, p_id bigint, p_load_id bigint, p_doc_type text, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare i record; result jsonb;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  select sender, filename into i from public.hy_inbox
   where id = p_id and session_id = p_session and status = 'waiting' for update;
  if not found then raise exception 'Someone already handled that file'; end if;
  result := public.hy_add_document(p_session, p_load_id, p_doc_type, p_body);
  update public.hy_inbox set status = 'filed', data = null where id = p_id;
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  select p_session, l.ref, coalesce(public.hy_member_name(p_session), 'Reviewer'),
         'Filed emailed ' || replace(p_doc_type, '_', ' '),
         left('From ' || i.sender || case when i.filename <> '' then ', ' || i.filename else '' end, 400)
  from public.hy_loads l where l.id = p_load_id;
  return public.hy_board(p_session);
end $$;

create function public.hy_discard_inbox(p_session uuid, p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  update public.hy_inbox set status = 'discarded', data = null
   where id = p_id and session_id = p_session and status = 'waiting';
end $$;

create or replace function public.hy_my_workspace() returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('session', s.id, 'team', s.team_name, 'name', m.name, 'full', s.full_access,
    'days_left', greatest(0, 30 - floor(extract(epoch from now() - s.created_at) / 86400))::int,
    'invite', s.invite_code, 'owner', m.is_owner, 'intake', s.intake_code)
  from public.hy_members m join public.hy_sessions s on s.id = m.session_id
  where m.user_id = auth.uid()
$$;

revoke execute on function
  public.hy_intake_known(text[]), public.hy_receive_email(text[],text,text,text,text,text,text,text),
  public.hy_list_inbox(uuid), public.hy_inbox_file(uuid,bigint),
  public.hy_file_inbox(uuid,bigint,bigint,text,text), public.hy_discard_inbox(uuid,bigint)
from public, anon, authenticated;
grant execute on function
  public.hy_intake_known(text[]), public.hy_receive_email(text[],text,text,text,text,text,text,text)
to service_role;
grant execute on function
  public.hy_list_inbox(uuid), public.hy_inbox_file(uuid,bigint),
  public.hy_file_inbox(uuid,bigint,bigint,text,text), public.hy_discard_inbox(uuid,bigint)
to authenticated;
