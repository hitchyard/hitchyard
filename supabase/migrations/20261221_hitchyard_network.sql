-- Independent Freight Network applications. Anyone can apply; only the owner can read them.
create table public.hy_network_applications (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  name text not null,
  email text not null,
  company text not null,
  role text not null,
  challenge text not null,
  details text not null default ''
);
create unique index on public.hy_network_applications (lower(email));
alter table public.hy_network_applications enable row level security;
revoke all on public.hy_network_applications from anon, authenticated;

-- p_website is a hidden field real people leave empty; bots fill it in.
create function public.hy_apply_network(p_name text, p_email text, p_company text, p_role text,
  p_challenge text, p_website text default '', p_details text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare n text := trim(coalesce(p_name,'')); e text := lower(trim(coalesce(p_email,'')));
  c text := trim(coalesce(p_company,'')); r text := trim(coalesce(p_role,''));
begin
  if coalesce(p_website,'') <> '' then return; end if;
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
  -- Applying twice looks the same to the person and saves nothing new.
  insert into public.hy_network_applications (name, email, company, role, challenge, details)
  values (n, e, c, r, p_challenge, trim(coalesce(p_details,''))) on conflict do nothing;
end $$;

create function public.hy_list_network() returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.hy_members where user_id = auth.uid() and is_owner) then
    raise exception 'Not allowed';
  end if;
  return coalesce((select jsonb_agg(to_jsonb(a) order by a.id desc)
    from (select * from public.hy_network_applications order by id desc limit 300) a), '[]');
end $$;

revoke execute on function public.hy_apply_network(text,text,text,text,text,text,text), public.hy_list_network()
  from public, anon, authenticated;
grant execute on function public.hy_apply_network(text,text,text,text,text,text,text) to anon, authenticated;
grant execute on function public.hy_list_network() to authenticated;
