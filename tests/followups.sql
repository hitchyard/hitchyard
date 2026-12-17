-- Database tests: applications become prospects; due follow-ups list is service-only.
begin;
insert into public.hy_network_applications(name, email, company, role, challenge)
  values ('Ann Ray', 'ann@x.test', 'X Freight', 'Broker', 'Carrier fall-offs');
do $$ begin
  assert (select status from public.hy_prospects where lower(email) = 'ann@x.test') = 'applied', 'application becomes prospect';
  assert (select source from public.hy_prospects where lower(email) = 'ann@x.test') = 'application', 'source';
  update public.hy_prospects set status = 'member', follow_up = current_date - 1 where lower(email) = 'ann@x.test';
  insert into public.hy_prospects(name, email, follow_up, status) values ('Bo', 'bo@x.test', current_date, 'interested'),
    ('Cy', 'cy@x.test', current_date + 3, 'interested');
  insert into public.hy_interviews(who, follow_up, follow_up_note) values ('Di', current_date - 2, 'Send details');
  assert jsonb_array_length(public.hy_followups_due()) = 2, 'due: Bo and Di only: ' || public.hy_followups_due()::text;
  assert public.hy_followups_due()->0->>'who' = 'Di', 'oldest first';
end $$;
-- A second application from the same person updates, never duplicates or errors.
insert into public.hy_network_applications(name, email, company, role, challenge, at)
  values ('Bo', 'BO@x.test', 'B Co', 'Owner', 'Paperwork', now());
do $$ begin
  assert (select count(*) from public.hy_prospects where lower(email) = 'bo@x.test') = 1, 'no duplicate prospect';
  assert (select status from public.hy_prospects where lower(email) = 'bo@x.test') = 'applied', 'moved to applied';
end $$;
do $$ begin
  set local role authenticated;
  begin perform public.hy_followups_due(); assert false, 'authenticated ran it'; exception when insufficient_privilege then null; end;
  reset role;
end $$;
rollback;
\echo followups tests passed
