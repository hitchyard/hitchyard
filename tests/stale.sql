-- Database tests: overdue approved posts are spread out, not published in a burst.
begin;
delete from public.hy_posts; delete from public.hy_registrations; delete from public.hy_roundtables;
insert into public.hy_posts(body, status, scheduled_at, attempts) select 'old ' || g, 'approved', now() - interval '10 days' + g * interval '1 day', 0 from generate_series(1, 4) g;
insert into public.hy_posts(body, status, scheduled_at, attempts) values ('recent', 'approved', now() - interval '2 hours', 0), ('future', 'approved', now() + interval '3 days', 0);
insert into public.hy_roundtables(title, starts_at, status) values ('Past RT', now() - interval '3 days', 'scheduled');
insert into public.hy_posts(body, status, scheduled_at, attempts, roundtable_id) select 'promo', 'approved', now() - interval '6 days', 0, id from public.hy_roundtables;
do $$ declare n int; slots int; begin
  n := public.hy_reschedule_stale();
  assert n = 4, 'four old posts moved: ' || n;
  assert (select count(distinct scheduled_at) from public.hy_posts where body like 'old %') = 4, 'distinct slots';
  assert (select min(scheduled_at) from public.hy_posts where body like 'old %') > now(), 'all in the future';
  assert (select bool_and(extract(dow from scheduled_at at time zone 'America/Denver') in (2,4)) from public.hy_posts where body like 'old %'), 'Tue/Thu';
  assert (select scheduled_at < now() from public.hy_posts where body = 'recent'), 'recent untouched';
  assert (select status from public.hy_posts where body = 'promo') = 'rejected', 'stale promo rejected';
  assert (select order_ok from (select bool_and(a.scheduled_at < b.scheduled_at) order_ok from public.hy_posts a join public.hy_posts b on a.body < b.body and a.body like 'old %' and b.body like 'old %') s), 'order kept';
  assert public.hy_reschedule_stale() = 0, 'second run does nothing';
end $$;
rollback;
\echo stale tests passed
