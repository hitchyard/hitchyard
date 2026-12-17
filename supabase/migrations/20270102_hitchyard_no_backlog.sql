-- If LinkedIn is connected late, approved posts whose time has long passed must not all go out at once.
-- Posts more than 36 hours overdue move to the next free Tuesday or Thursday 11:00 AM Mountain slots, in their original order.
-- Roundtable promotion posts for a meeting that has started are rejected instead.
create function public.hy_reschedule_stale() returns int
language plpgsql security definer set search_path = '' as $$
declare p public.hy_posts; n int := 0; d date; ts timestamptz;
begin
  update public.hy_posts x set status = 'rejected', updated_at = now()
   where x.venture = 'freight' and x.status = 'approved' and x.scheduled_at < now() - interval '36 hours'
     and x.roundtable_id is not null
     and exists (select 1 from public.hy_roundtables r where r.id = x.roundtable_id and r.starts_at < now() + interval '1 day');
  for p in select * from public.hy_posts where venture = 'freight' and status = 'approved' and attempts = 0
            and scheduled_at < now() - interval '36 hours' order by scheduled_at, id for update loop
    ts := null; d := (now() at time zone 'America/Denver')::date;
    for k in 0 .. 365 loop
      if extract(dow from d + k) in (2, 4) then
        ts := (((d + k) + time '11:00') at time zone 'America/Denver');
        if ts > now() + interval '30 minutes' and not exists (select 1 from public.hy_posts z where z.scheduled_at = ts and z.status in ('approved','publishing','published')) then exit; end if;
        ts := null;
      end if;
    end loop;
    if ts is null then continue; end if;
    update public.hy_posts set scheduled_at = ts, updated_at = now() where id = p.id;
    n := n + 1;
  end loop;
  return n;
end $$;
revoke execute on function public.hy_reschedule_stale() from public, anon, authenticated;
grant execute on function public.hy_reschedule_stale() to service_role;
