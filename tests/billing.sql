-- Database tests for billing. Run against a scratch database that has every migration applied
-- and a stand-in "auth" schema (see tests/README.md):  psql -v ON_ERROR_STOP=1 -f tests/billing.sql
-- Every check is an ASSERT; the script stops at the first failure.
begin;

insert into auth.users(email) values ('a@t.test'), ('b@t.test');
insert into public.hy_sessions(team_name) values ('Acme'), ('Other');
insert into public.hy_members(user_id, session_id, name)
  select u.id, s.id, 'Ann' from auth.users u join public.hy_sessions s
    on (u.email = 'a@t.test' and s.team_name = 'Acme') or (u.email = 'b@t.test' and s.team_name = 'Other');

create function pg_temp.as_user(e text) returns void language sql as
  $$ select set_config('request.jwt.claim.sub', (select id::text from auth.users where email = e), false) $$;
select set_config('t.acme', (select id::text from public.hy_sessions where team_name = 'Acme'), false),
       set_config('t.other', (select id::text from public.hy_sessions where team_name = 'Other'), false);
create function pg_temp.acme() returns uuid language sql as $$ select current_setting('t.acme')::uuid $$;
create function pg_temp.other() returns uuid language sql as $$ select current_setting('t.other')::uuid $$;

-- Runs one call as the server's service role and returns its result (null for functions that return nothing).
create function pg_temp.svc(q text) returns jsonb language plpgsql as $$
declare r jsonb;
begin
  execute 'set local role service_role';
  begin execute 'select to_jsonb(' || q || ')' into r;
  exception when others then execute 'reset role'; raise; end;
  execute 'reset role';
  return r;
end $$;
create function pg_temp.svc_do(q text) returns void language plpgsql as $$
begin
  execute 'set local role service_role'; execute 'select ' || q; execute 'reset role';
exception when others then execute 'reset role'; raise;
end $$;

-- Makes n loads for a team; each ends up with several open exceptions.
create function pg_temp.make_exceptions(p_email text, p_session uuid, p_prefix text, n int) returns void language plpgsql as $$
declare i int; l bigint;
begin
  perform pg_temp.as_user(p_email);
  for i in 1..n loop
    perform public.hy_add_load(p_session, p_prefix || i, 'A to B', 'Carrier');
    select id into l from public.hy_loads where session_id = p_session and ref = p_prefix || i;
    perform public.hy_add_document(p_session, l, 'check_in', format(E'Load: %s\nStatus: delivered', p_prefix || i));
  end loop;
end $$;

-- Decides the next n open exceptions of a team, in order. Returns how many were decided.
create function pg_temp.decide(p_email text, p_session uuid, n int) returns int language plpgsql as $$
declare x bigint; done int := 0;
begin
  perform pg_temp.as_user(p_email);
  for x in select e.id from public.hy_exceptions e join public.hy_loads l on l.id = e.load_id
            where l.session_id = p_session and e.status = 'open' order by e.id limit n loop
    perform public.hy_decide(p_session, x, 'approved', 'Ann', '');
    done := done + 1;
  end loop;
  return done;
end $$;

select pg_temp.make_exceptions('a@t.test', pg_temp.acme(), 'A', 28);
select pg_temp.make_exceptions('b@t.test', pg_temp.other(), 'B', 2);
do $$ begin
  assert (select count(*) from public.hy_exceptions e join public.hy_loads l on l.id = e.load_id where l.session_id = pg_temp.acme()) >= 80,
    'need at least 80 exceptions for the allowance tests';
end $$;

-- 1. A pilot team: reviews are recorded as included and never billed, and nothing is blocked.
do $$ begin
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 3) = 3;
  assert (select count(*) from public.hy_usage where session_id = pg_temp.acme() and status = 'included' and not billable) = 3, 'pilot reviews included';
  assert (public.hy_billing(pg_temp.acme())->>'paid')::boolean = false;
  assert (public.hy_billing(pg_temp.acme())->>'allowance')::int = 50, 'pilot allowance is 50';
end $$;

-- 2. Make the team a paid Shipment Exception Desk subscriber, as the webhook would.
do $$ begin
  assert pg_temp.svc(format('public.hy_billing_sync(%L,%L,%L,%L,%L,now() - interval ''10 days'', now() + interval ''20 days'')',
    'cus_acme', 'sub_1', pg_temp.acme(), 'core', 'active')) = to_jsonb(pg_temp.acme()::text), 'team linked to the customer';
end $$;
delete from public.hy_usage where session_id = pg_temp.acme();   -- scratch data only: start the paid month clean

-- 3. 75 reviews are inside the allowance.
do $$ begin
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 75) = 75;
  assert (select count(*) from public.hy_usage where session_id = pg_temp.acme() and not billable) = 75;
  assert (public.hy_billing(pg_temp.acme())->>'allowance')::int = 75 and (public.hy_billing(pg_temp.acme())->>'used')::int = 75;
end $$;

-- 4. The 76th is refused without authorization, and the exception stays open.
do $$ declare msg text; before_open int;
begin
  select count(*) into before_open from public.hy_exceptions e join public.hy_loads l on l.id = e.load_id where l.session_id = pg_temp.acme() and e.status = 'open';
  begin
    perform pg_temp.decide('a@t.test', pg_temp.acme(), 1);
    assert false, 'the 76th review should have been refused';
  exception when raise_exception then
    get stacked diagnostics msg = message_text;
    assert msg like '%75 exception reviews for this month are used%', 'message: ' || msg;
  end;
  assert (select count(*) from public.hy_exceptions e join public.hy_loads l on l.id = e.load_id where l.session_id = pg_temp.acme() and e.status = 'open') = before_open, 'refused review leaves exception open';
  assert (select count(*) from public.hy_usage where session_id = pg_temp.acme()) = 75, 'no usage row for a refused review';
end $$;

-- 5. Authorization has limits: bad caps, pilot teams and outsiders are refused.
do $$ begin
  perform pg_temp.as_user('a@t.test');
  begin perform public.hy_set_overage_authorization(pg_temp.acme(), 50); assert false, 'cap under $1'; exception when raise_exception then null; end;
  begin perform public.hy_set_overage_authorization(pg_temp.acme(), 200); assert false, 'cap under one $3.00 review'; exception when raise_exception then null; end;
  begin perform public.hy_set_overage_authorization(pg_temp.other(), 600); assert false, 'outsider'; exception when raise_exception then null; end;
  perform pg_temp.as_user('b@t.test');
  begin perform public.hy_set_overage_authorization(pg_temp.other(), 600); assert false, 'pilot team'; exception when raise_exception then null; end;
  begin perform public.hy_billing(pg_temp.acme()); assert false, 'outsider read'; exception when raise_exception then null; end;
end $$;

-- 6. Authorize $6.00 a month at $3.00 each: two additional reviews go through, the third does not.
do $$ declare b jsonb; msg text;
begin
  perform pg_temp.as_user('a@t.test');
  b := public.hy_set_overage_authorization(pg_temp.acme(), 600);
  assert (b->>'cap_cents')::int = 600 and b->>'authorized_by' = 'Ann';
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 2) = 2;
  b := public.hy_billing(pg_temp.acme());
  assert (b->>'used')::int = 77 and (b->>'additional')::int = 2 and (b->>'estimated_cents')::int = 600, b::text;
  begin
    perform pg_temp.decide('a@t.test', pg_temp.acme(), 1);
    assert false, 'third additional review should hit the limit';
  exception when raise_exception then
    get stacked diagnostics msg = message_text;
    assert msg like '%monthly limit of $6.00%', msg;
  end;
  assert (select count(*) from public.hy_usage where session_id = pg_temp.acme() and billable and unit_cents = 300 and status = 'pending') = 2;
  assert (select count(*) from public.hy_audit where session_id = pg_temp.acme() and action like 'Additional review recorded%') = 2, 'each billable review is in the audit log';
end $$;

-- 7. The same exception can never be recorded twice.
do $$ declare x bigint; n int;
begin
  select exception_id into x from public.hy_usage where session_id = pg_temp.acme() and billable limit 1;
  select count(*) into n from public.hy_usage;
  perform public.hy_record_review(pg_temp.acme(), x);
  assert (select count(*) from public.hy_usage) = n, 'recording again adds nothing';
  begin insert into public.hy_usage (session_id, exception_id, load_ref, title, plan, period_start, period_end, billable, unit_cents, status)
    values (pg_temp.acme(), x, 'X', 'X', 'core', now(), now(), true, 300, 'pending'); assert false; exception when unique_violation then null; end;
  perform pg_temp.as_user('a@t.test');
  begin perform public.hy_decide(pg_temp.acme(), x, 'approved', 'Ann', ''); assert false, 'decided twice'; exception when raise_exception then null; end;
end $$;

-- 8. Only the server may use the Stripe functions; teams cannot read the ledger.
do $$ begin
  set local role authenticated;
  begin perform public.hy_billing_claim('cus_acme', 'in_x'); assert false, 'claim'; exception when insufficient_privilege then null; end;
  begin perform public.hy_billing_sync('c','s',null,'core','active',null,null); assert false, 'sync'; exception when insufficient_privilege then null; end;
  begin perform public.hy_stripe_event_begin('evt','t'); assert false, 'event'; exception when insufficient_privilege then null; end;
  begin perform count(*) from public.hy_usage; assert false, 'ledger'; exception when insufficient_privilege then null; end;
  begin perform public.hy_record_review(pg_temp.acme(), 1); assert false, 'record'; exception when insufficient_privilege then null; end;
  set local role anon;
  begin perform public.hy_billing(pg_temp.acme()); assert false, 'anon billing'; exception when insufficient_privilege then null; end;
  reset role;
end $$;

-- 9. Invoice time: claim, retry, mark invoiced, release.
do $$ declare c jsonb;
begin
  assert pg_temp.svc($q$public.hy_billing_claim('cus_nobody', 'in_0')$q$) is null, 'unknown customer';
  c := pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_1')$q$);
  assert c->'lines' = '[{"unit_cents": 300, "quantity": 2}]'::jsonb, c::text;
  assert pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_1')$q$)->'lines' = c->'lines', 'same invoice again gives the same batch';
  assert pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_2')$q$)->'lines' = '[]'::jsonb, 'another invoice does not take claimed reviews';
  perform pg_temp.svc_do($q$public.hy_billing_release('in_1')$q$);
  assert (select count(*) from public.hy_usage where status = 'pending' and billable) = 2, 'released back to pending';
  c := pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_3')$q$);
  assert (c->'lines'->0->>'quantity')::int = 2;
  perform pg_temp.svc_do($q$public.hy_billing_mark_invoiced('in_3', 300, 'ii_1')$q$);
  assert (select count(*) from public.hy_usage where status = 'invoiced' and invoice_item_id = 'ii_1') = 2;
  assert pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_3')$q$)->'lines' = '[]'::jsonb, 'an invoiced review is not claimed again';
  assert pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_4')$q$)->'lines' = '[]'::jsonb;
  perform pg_temp.svc_do($q$public.hy_billing_invoice_status('cus_acme', 'in_3', 'failed')$q$);
  assert (select payment_failed_at is not null from public.hy_sessions where id = pg_temp.acme());
  assert (public.hy_billing(pg_temp.acme())->>'payment_failed')::boolean, 'customer sees the failed payment';
  perform pg_temp.svc_do($q$public.hy_billing_invoice_status('cus_acme', 'in_3', 'paid')$q$);
  assert (select count(*) from public.hy_usage where status = 'paid') = 2;
  assert (select payment_failed_at is null from public.hy_sessions where id = pg_temp.acme());
end $$;

-- 10. A voided invoice marks its reviews void and says so in the audit log.
update public.hy_sessions set overage_cap_cents = 2000 where id = pg_temp.acme();
do $$ begin
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 1) = 1;
  perform pg_temp.svc($q$public.hy_billing_claim('cus_acme', 'in_5')$q$);
  perform pg_temp.svc_do($q$public.hy_billing_mark_invoiced('in_5', 300, 'ii_2')$q$);
  perform pg_temp.svc_do($q$public.hy_billing_invoice_status('cus_acme', 'in_5', 'void')$q$);
  assert (select status from public.hy_usage where invoice_id = 'in_5') = 'void';
  assert (select count(*) from public.hy_audit where action = 'Invoice cancelled') = 1;
end $$;

-- 11. Stripe event de-duplication.
do $$ begin
  assert pg_temp.svc($q$public.hy_stripe_event_begin('evt_1', 'invoice.created')$q$) = 'true'::jsonb;
  assert pg_temp.svc($q$public.hy_stripe_event_begin('evt_1', 'invoice.created')$q$) = 'false'::jsonb, 'a repeat is ignored';
  perform pg_temp.svc_do($q$public.hy_stripe_event_end('evt_1', 'error', 'boom')$q$);
  assert pg_temp.svc($q$public.hy_stripe_event_begin('evt_1', 'invoice.created')$q$) = 'true'::jsonb, 'a failed event is retried';
  perform pg_temp.svc_do($q$public.hy_stripe_event_end('evt_1', 'done')$q$);
  assert pg_temp.svc($q$public.hy_stripe_event_begin('evt_1', 'invoice.created')$q$) = 'false'::jsonb;
end $$;

-- 12. Subscription sync: linking, strangers, old subscriptions, a new month.
do $$ begin
  assert pg_temp.svc($q$public.hy_billing_sync('cus_x','sub_x',null,'core','active',null,null)$q$) is null, 'unknown customer and no team';
  assert pg_temp.svc(format('public.hy_billing_sync(%L,%L,%L,%L,%L,null,null)', 'cus_evil', 'sub_e', pg_temp.acme(), 'scale', 'active')) is null,
    'a team that already has a customer cannot be re-linked';
  assert pg_temp.svc($q$public.hy_billing_sync('cus_acme','sub_old',null,'scale','canceled',null,null)$q$) = to_jsonb(pg_temp.acme()::text);
  assert (select plan from public.hy_sessions where id = pg_temp.acme()) = 'core'
     and (select billing_status from public.hy_sessions where id = pg_temp.acme()) = 'active', 'an old cancelled subscription changes nothing';
  perform pg_temp.svc($q$public.hy_billing_sync('cus_acme','sub_1',null,'core','active',now(),now() + interval '30 days')$q$);
  assert (public.hy_billing(pg_temp.acme())->>'used')::int = 0, 'a new billing month starts at zero';
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 1) = 1;
  assert (select billable from public.hy_usage order by id desc limit 1) = false, 'new month, first review is included';
end $$;

-- 13. Plan changes: Multi-Workflow has a larger allowance and a lower rate.
do $$ declare b jsonb; begin
  perform pg_temp.svc($q$public.hy_billing_sync('cus_acme','sub_1',null,'growth','active',null,null)$q$);
  b := public.hy_billing(pg_temp.acme());
  assert b->>'plan_name' = 'Multi-Workflow Exception Desk' and (b->>'allowance')::int = 250 and (b->>'rate_cents')::int = 250, b::text;
end $$;

-- 14. A cancelled subscription is no longer a paid plan: reviews are not billed.
do $$ begin
  perform pg_temp.svc($q$public.hy_billing_sync('cus_acme','sub_1',null,'growth','canceled',null,null)$q$);
  assert (public.hy_billing(pg_temp.acme())->>'paid')::boolean = false;
  assert pg_temp.decide('a@t.test', pg_temp.acme(), 1) = 1;
  assert (select count(*) from public.hy_usage where billable and status = 'pending') = 0;
end $$;

-- 15. Turning authorization off.
do $$ begin
  perform pg_temp.svc($q$public.hy_billing_sync('cus_acme','sub_1',null,'core','active',null,null)$q$);
  perform pg_temp.as_user('a@t.test');
  assert public.hy_set_overage_authorization(pg_temp.acme(), null)->>'cap_cents' is null;
end $$;

select 'billing tests passed' as result;
rollback;
