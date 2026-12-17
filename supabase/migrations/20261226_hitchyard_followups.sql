-- 1. Applications to the Ops Desk become prospects (status "applied"), so one list holds everyone.
-- 2. A service-only list of follow-ups that are due, for the daily email to the owner.
-- 3. A 5-minute scheduler that publishes due LinkedIn posts (skipped where pg_cron / pg_net are unavailable).

create function public.hy_application_to_prospect() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  insert into public.hy_prospects (venture, name, company, title, email, status, source, notes, qualified)
  values ('freight', left(new.name, 80), left(new.company, 100), left(new.role, 80), left(new.email, 120),
          'applied', 'application', left('Applied to the Ops Desk: ' || new.challenge, 1000), true)
  on conflict (venture, lower(email)) where email <> ''
  do update set status = case when public.hy_prospects.status in ('member') then public.hy_prospects.status else 'applied' end,
                updated_at = now();
  return new;
exception when others then
  return new; -- never block an application because the prospect list failed
end $$;
revoke execute on function public.hy_application_to_prospect() from public, anon, authenticated;

create trigger hy_applications_to_prospects after insert on public.hy_network_applications
  for each row execute function public.hy_application_to_prospect();

-- Bring in everyone who has already applied.
insert into public.hy_prospects (venture, name, company, title, email, status, source, notes, qualified)
select 'freight', left(a.name, 80), left(a.company, 100), left(a.role, 80), left(a.email, 120), 'applied', 'application',
       left('Applied to the Ops Desk: ' || a.challenge, 1000), true
  from public.hy_network_applications a
on conflict (venture, lower(email)) where email <> '' do nothing;

create function public.hy_followups_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(x order by x->>'due'), '[]'::jsonb) from (
    select jsonb_build_object('kind', 'prospect', 'who', p.name, 'company', p.company, 'status', p.status,
                              'note', p.notes, 'due', p.follow_up) x
      from public.hy_prospects p
     where p.venture = 'freight' and p.follow_up <= current_date and p.status not in ('member', 'not_interested')
    union all
    select jsonb_build_object('kind', 'interview', 'who', i.who, 'company', i.company, 'status', i.test_interest,
                              'note', i.follow_up_note, 'due', i.follow_up)
      from public.hy_interviews i where i.venture = 'freight' and i.follow_up <= current_date
  ) t
$$;
revoke execute on function public.hy_followups_due() from public, anon, authenticated;
grant execute on function public.hy_followups_due() to service_role;

do $$
begin
  if exists (select 1 from pg_available_extensions where name = 'pg_cron')
     and exists (select 1 from pg_available_extensions where name = 'pg_net') then
    create extension if not exists pg_cron with schema pg_catalog;
    create extension if not exists pg_net with schema extensions;
    perform cron.unschedule(jobid) from cron.job where jobname = 'hy-linkedin-publish';
    perform cron.schedule('hy-linkedin-publish', '*/5 * * * *',
      $job$select net.http_get(url := 'https://hitchyard.com/api/linkedin')$job$);
  end if;
end $$;
