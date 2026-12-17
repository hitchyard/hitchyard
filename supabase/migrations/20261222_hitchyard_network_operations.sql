-- Ops Desk operations: a stage and notes for each applicant (set by the owner), and
-- hy_apply_network now says whether the application was new, so a welcome email is sent once.
alter table public.hy_network_applications
  add column stage text not null default 'applied'
    check (stage in ('applied','interviewee','tester','pilot','paying','not_interested')),
  add column notes text not null default '';

drop function public.hy_apply_network(text,text,text,text,text,text,text);
create function public.hy_apply_network(p_name text, p_email text, p_company text, p_role text,
  p_challenge text, p_website text default '', p_details text default '') returns boolean
language plpgsql security definer set search_path = '' as $$
declare n text := trim(coalesce(p_name,'')); e text := lower(trim(coalesce(p_email,'')));
  c text := trim(coalesce(p_company,'')); r text := trim(coalesce(p_role,'')); added int;
begin
  if coalesce(p_website,'') <> '' then return false; end if;
  if char_length(n) not between 1 and 80 then raise exception 'Enter your name'; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(e) > 120 then raise exception 'Enter a valid work email'; end if;
  if char_length(c) not between 1 and 100 then raise exception 'Enter your company or brokerage'; end if;
  if char_length(r) not between 1 and 80 then raise exception 'Enter your role'; end if;
  if p_challenge is null or p_challenge not in ('Missing proof of delivery','Carrier fall-offs','Detention disputes',
     'Appointment delays','Shipment documentation','Other') then raise exception 'Choose your biggest challenge'; end if;
  if char_length(trim(coalesce(p_details,''))) > 500 then raise exception 'Keep the details to 500 characters'; end if;
  perform pg_advisory_xact_lock(724004);
  if (select count(*) from public.hy_network_applications where at > now() - interval '1 hour') >= 60 then
    raise exception 'Applications are busy. Please try again in an hour.';
  end if;
  insert into public.hy_network_applications (name, email, company, role, challenge, details)
  values (n, e, c, r, p_challenge, trim(coalesce(p_details,''))) on conflict do nothing;
  get diagnostics added = row_count;
  return added > 0;
end $$;

create function public.hy_set_network_member(p_id bigint, p_stage text, p_notes text default '') returns void
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.hy_members where user_id = auth.uid() and is_owner) then
    raise exception 'Not allowed';
  end if;
  if char_length(coalesce(p_notes,'')) > 1000 then raise exception 'Keep notes to 1000 characters'; end if;
  update public.hy_network_applications set stage = p_stage, notes = coalesce(p_notes,'') where id = p_id;
end $$;

revoke execute on function public.hy_apply_network(text,text,text,text,text,text,text),
  public.hy_set_network_member(bigint,text,text) from public, anon, authenticated;
grant execute on function public.hy_apply_network(text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.hy_set_network_member(bigint,text,text) to authenticated;
