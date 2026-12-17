-- Billing for Shipment Exception Desk.
-- Stripe is the source of truth for the plan, the billing period and payment status; the
-- webhook copies them here. This file keeps the per-exception usage ledger, enforces the
-- monthly allowance and the customer's written authorization, and hands the server one batch
-- of authorized overage per invoice so a customer is charged once a month.

alter table public.hy_sessions
  add column plan text not null default 'pilot' check (plan in ('pilot','core','growth','scale')),
  add column stripe_customer_id text unique,
  add column stripe_subscription_id text,
  add column billing_status text not null default 'none'
    check (billing_status in ('none','incomplete','trialing','active','past_due','unpaid','canceled')),
  add column period_start timestamptz,
  add column period_end timestamptz,
  add column overage_cap_cents int check (overage_cap_cents is null or overage_cap_cents between 100 and 1000000),
  add column overage_authorized_by text,
  add column overage_authorized_at timestamptz,
  add column founding_eligible boolean not null default false,
  add column payment_failed_at timestamptz;

-- One row per reviewed exception, ever. The unique exception_id is what stops double billing.
create table public.hy_usage (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.hy_sessions(id),
  exception_id bigint not null unique references public.hy_exceptions(id),
  load_ref text not null,
  title text not null,
  plan text not null,
  period_start timestamptz not null,
  period_end timestamptz not null,
  billable boolean not null,
  unit_cents int not null default 0 check (unit_cents >= 0),
  status text not null check (status in ('included','pending','invoicing','invoiced','paid','void')),
  invoice_id text,
  invoice_item_id text,
  created_at timestamptz not null default now(),
  check (billable or status = 'included'),
  check (not billable or unit_cents > 0)
);
create index on public.hy_usage (session_id, period_start);
create index on public.hy_usage (invoice_id) where invoice_id is not null;

-- Every Stripe event seen once, so a repeated delivery is not processed twice.
create table public.hy_stripe_events (
  id text primary key,
  type text not null,
  received_at timestamptz not null default now(),
  attempts int not null default 1,
  status text not null default 'processing' check (status in ('processing','done','ignored','error')),
  note text not null default ''
);

alter table public.hy_usage enable row level security;
alter table public.hy_stripe_events enable row level security;
revoke all on public.hy_usage, public.hy_stripe_events from anon, authenticated;

-- What each plan includes. The allowance is exception reviews a month.
create function public.hy_plan_terms(p text) returns jsonb
language sql immutable set search_path = '' as $$
  select case p
    when 'core'   then jsonb_build_object('name','Shipment Exception Desk','allowance',75,'loads',250,'rate_cents',300)
    when 'growth' then jsonb_build_object('name','Multi-Workflow Exception Desk','allowance',250,'loads',750,'rate_cents',250)
    when 'scale'  then jsonb_build_object('name','High-Volume Exception Desk','allowance',650,'loads',2000,'rate_cents',200)
    else jsonb_build_object('name','Design Partner Pilot','allowance',50,'loads',200,'rate_cents',0) end
$$;

-- The billing month: Stripe's period for a subscriber, 30-day blocks from sign-up for a pilot.
create function public.hy_period(s public.hy_sessions) returns table(period_start timestamptz, period_end timestamptz)
language sql stable set search_path = '' as $$
  select coalesce(s.period_start, s.created_at + make_interval(days => 30 * floor(extract(epoch from now() - s.created_at) / 2592000)::int)),
         coalesce(s.period_end,   s.created_at + make_interval(days => 30 * (floor(extract(epoch from now() - s.created_at) / 2592000)::int + 1)))
$$;

-- Records one review. Inside the allowance it is included. Past it, the review goes ahead only
-- if the customer has authorized additional reviews and the monthly limit they set is not reached;
-- otherwise this raises, which undoes the decision that called it.
create function public.hy_record_review(p_session uuid, p_exception bigint) returns void
language plpgsql set search_path = '' as $$
declare s public.hy_sessions; e record; t jsonb; ps timestamptz; pe timestamptz;
  paid boolean; used int; extra int; bill boolean := false; allowance int; rate int; plan_used text;
begin
  select * into s from public.hy_sessions where id = p_session for update;
  select x.title, l.ref into e from public.hy_exceptions x join public.hy_loads l on l.id = x.load_id
   where x.id = p_exception and l.session_id = p_session;
  if not found then raise exception 'That exception is not in this workspace'; end if;
  if exists (select 1 from public.hy_usage where exception_id = p_exception) then return; end if;

  paid := s.plan <> 'pilot' and s.billing_status in ('active','trialing','past_due');
  plan_used := case when paid then s.plan else 'pilot' end;
  t := public.hy_plan_terms(plan_used);
  allowance := (t->>'allowance')::int; rate := (t->>'rate_cents')::int;
  select p.period_start, p.period_end into ps, pe from public.hy_period(s) p;
  select count(*), count(*) filter (where billable) into used, extra
    from public.hy_usage where session_id = p_session and period_start = ps;

  if paid and used >= allowance then
    if s.overage_cap_cents is null then
      raise exception 'Your plan''s % exception reviews for this month are used. Turn on additional reviews at $% each in Billing, then try again.',
        allowance, to_char(rate / 100.0, 'FM990.00');
    end if;
    if (extra + 1) * rate > s.overage_cap_cents then
      raise exception 'Your monthly limit of $% for additional reviews is reached. Raise it in Billing, then try again.',
        to_char(s.overage_cap_cents / 100.0, 'FM999,990.00');
    end if;
    bill := true;
  end if;

  insert into public.hy_usage (session_id, exception_id, load_ref, title, plan, period_start, period_end, billable, unit_cents, status)
  values (p_session, p_exception, e.ref, e.title, plan_used, ps, pe, bill, case when bill then rate else 0 end,
          case when bill then 'pending' else 'included' end);
  if bill then
    insert into public.hy_audit (session_id, load_ref, actor, action, detail)
    values (p_session, e.ref, 'Hitchyard', 'Additional review recorded: ' || e.title,
      format('$%s, authorized by %s on %s (monthly limit $%s).', to_char(rate / 100.0, 'FM990.00'),
             coalesce(s.overage_authorized_by, 'the customer'), to_char(s.overage_authorized_at, 'Mon DD YYYY'),
             to_char(s.overage_cap_cents / 100.0, 'FM999,990.00')));
  end if;
end $$;

-- The decision function from the team login migration, now recording the review.
create or replace function public.hy_decide(p_session uuid, p_exception_id bigint, p_decision text, p_name text, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; who text; why text := trim(coalesce(p_note,''));
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown demo session'; end if;
  who := coalesce(public.hy_member_name(p_session), trim(coalesce(p_name,'')));
  if p_decision is null or p_decision not in ('approved','rejected') then raise exception 'Decision must be approved or rejected'; end if;
  if char_length(who) not between 1 and 60 then raise exception 'Enter your name (60 characters at most)'; end if;
  if char_length(why) > 500 then raise exception 'Note must be 500 characters or fewer'; end if;
  if p_decision = 'rejected' and why = '' then raise exception 'Say why you are rejecting'; end if;
  update public.hy_exceptions e
     set status = p_decision, decided_by = who, decision_note = why, decided_at = now()
    from public.hy_loads l
   where e.id = p_exception_id and l.id = e.load_id and l.session_id = p_session and e.status = 'open'
  returning e.title, e.recommendation, l.ref into r;
  if not found then raise exception 'That exception is not open'; end if;
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  values (p_session, r.ref, who, initcap(p_decision) || ': ' || r.title,
          case when why = '' then r.recommendation else why end);
  perform public.hy_record_review(p_session, p_exception_id);
  return public.hy_board(p_session);
end $$;

-- What the customer sees: plan, usage against the allowance, estimated charge, authorization.
create function public.hy_billing(p_session uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.hy_sessions; t jsonb; ps timestamptz; pe timestamptz; paid boolean; used int; extra int; cents int;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  select * into s from public.hy_sessions where id = p_session;
  paid := s.plan <> 'pilot' and s.billing_status in ('active','trialing','past_due');
  t := public.hy_plan_terms(case when paid then s.plan else 'pilot' end);
  select p.period_start, p.period_end into ps, pe from public.hy_period(s) p;
  select count(*), count(*) filter (where billable), coalesce(sum(unit_cents) filter (where billable), 0)
    into used, extra, cents from public.hy_usage where session_id = p_session and period_start = ps;
  return jsonb_build_object(
    'plan', s.plan, 'plan_name', t->>'name', 'paid', paid, 'status', s.billing_status,
    'has_customer', s.stripe_customer_id is not null, 'founding', s.founding_eligible and not paid,
    'period_start', ps, 'period_end', pe,
    'allowance', (t->>'allowance')::int, 'loads', (t->>'loads')::int, 'rate_cents', (t->>'rate_cents')::int,
    'used', used, 'additional', extra, 'estimated_cents', cents,
    'cap_cents', s.overage_cap_cents, 'authorized_by', s.overage_authorized_by, 'authorized_at', s.overage_authorized_at,
    'payment_failed', s.payment_failed_at is not null,
    'recent', coalesce((select jsonb_agg(jsonb_build_object('load', u.load_ref, 'title', u.title, 'at', u.created_at,
        'billable', u.billable, 'cents', u.unit_cents, 'status', u.status) order by u.id desc)
      from (select * from public.hy_usage where session_id = p_session and period_start = ps order by id desc limit 25) u), '[]'));
end $$;

-- A team member turns additional reviews on (with a monthly dollar limit) or off (null).
create function public.hy_set_overage_authorization(p_session uuid, p_cap_cents int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s public.hy_sessions; who text; rate int;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  select * into s from public.hy_sessions where id = p_session for update;
  who := coalesce(public.hy_member_name(p_session), 'A team member');
  if p_cap_cents is null or p_cap_cents = 0 then
    update public.hy_sessions set overage_cap_cents = null, overage_authorized_by = null, overage_authorized_at = null where id = p_session;
    insert into public.hy_audit (session_id, load_ref, actor, action, detail)
    values (p_session, 'Billing', who, 'Turned off additional reviews', 'Reviews beyond the monthly allowance are not processed.');
  else
    if s.plan = 'pilot' or s.billing_status not in ('active','trialing','past_due') then
      raise exception 'Additional reviews are available once you have a paid plan';
    end if;
    if p_cap_cents not between 100 and 1000000 then raise exception 'Choose a monthly limit between $1 and $10,000'; end if;
    rate := (public.hy_plan_terms(s.plan)->>'rate_cents')::int;
    if p_cap_cents < rate then
      raise exception 'The monthly limit must cover at least one additional review ($%)', to_char(rate / 100.0, 'FM990.00');
    end if;
    update public.hy_sessions set overage_cap_cents = p_cap_cents, overage_authorized_by = who, overage_authorized_at = now() where id = p_session;
    insert into public.hy_audit (session_id, load_ref, actor, action, detail)
    values (p_session, 'Billing', who, 'Authorized additional reviews',
      format('$%s each, up to $%s a month, added to the monthly invoice.', to_char(rate / 100.0, 'FM990.00'), to_char(p_cap_cents / 100.0, 'FM999,990.00')));
  end if;
  return public.hy_billing(p_session);
end $$;

-- For the server only, when it starts Checkout or the customer portal for a signed-in member.
create function public.hy_billing_target(p_session uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare s public.hy_sessions; e text;
begin
  if not public.hy_can_use(p_session) then raise exception 'Unknown workspace'; end if;
  select * into s from public.hy_sessions where id = p_session;
  select email into e from auth.users where id = auth.uid();
  return jsonb_build_object('team', s.team_name, 'customer', s.stripe_customer_id, 'email', e,
    'founding', s.founding_eligible, 'paid', s.plan <> 'pilot' and s.billing_status in ('active','trialing','past_due'));
end $$;

-- Everything below is called by the Stripe webhook with the service key.

-- Begins an event. False means it was already handled (or is being handled right now).
create function public.hy_stripe_event_begin(p_id text, p_type text) returns boolean
language plpgsql security definer set search_path = '' as $$
declare r boolean;
begin
  insert into public.hy_stripe_events (id, type) values (p_id, p_type)
  on conflict (id) do update set attempts = public.hy_stripe_events.attempts + 1, status = 'processing', received_at = now()
   where public.hy_stripe_events.status = 'error'
      or (public.hy_stripe_events.status = 'processing' and public.hy_stripe_events.received_at < now() - interval '5 minutes')
  returning true into r;
  return coalesce(r, false);
end $$;

create function public.hy_stripe_event_end(p_id text, p_status text, p_note text default '') returns void
language sql security definer set search_path = '' as $$
  update public.hy_stripe_events set status = p_status, note = left(coalesce(p_note, ''), 500) where id = p_id
$$;

-- Copies a subscription from Stripe. Matches the team by the saved customer, or by the team
-- that Checkout was started for. Returns the team, or null if the subscription is not ours.
create function public.hy_billing_sync(p_customer text, p_subscription text, p_session uuid, p_plan text,
  p_status text, p_start timestamptz, p_end timestamptz) returns uuid
language plpgsql security definer set search_path = '' as $$
declare s public.hy_sessions;
begin
  select * into s from public.hy_sessions where stripe_customer_id = p_customer for update;
  if not found and p_session is not null then
    select * into s from public.hy_sessions where id = p_session and stripe_customer_id is null for update;
  end if;
  if not found then return null; end if;
  if p_status not in ('incomplete','trialing','active','past_due','unpaid','canceled') then raise exception 'Unknown status %', p_status; end if;
  -- A cancelled old subscription must not undo a newer one.
  if p_status = 'canceled' and s.stripe_subscription_id is not null and s.stripe_subscription_id <> p_subscription then
    return s.id;
  end if;
  update public.hy_sessions set
    stripe_customer_id = p_customer, stripe_subscription_id = p_subscription,
    plan = coalesce(p_plan, plan), billing_status = p_status,
    period_start = coalesce(p_start, period_start), period_end = coalesce(p_end, period_end),
    payment_failed_at = case when p_status in ('active','trialing') then null else payment_failed_at end
  where id = s.id;
  return s.id;
end $$;

-- At invoice.created: takes the authorized, unbilled additional reviews for this invoice and
-- returns them grouped by price. Safe to call again for the same invoice.
create function public.hy_billing_claim(p_customer text, p_invoice text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare s uuid;
begin
  select id into s from public.hy_sessions where stripe_customer_id = p_customer for update;
  if s is null then return null; end if;
  update public.hy_usage set status = 'invoicing', invoice_id = p_invoice
   where session_id = s and billable and status = 'pending';
  return jsonb_build_object('session', s, 'lines', coalesce((
    select jsonb_agg(jsonb_build_object('unit_cents', unit_cents, 'quantity', n) order by unit_cents desc)
      from (select unit_cents, count(*) n from public.hy_usage
             where session_id = s and invoice_id = p_invoice and status = 'invoicing' group by unit_cents) g), '[]'));
end $$;

create function public.hy_billing_mark_invoiced(p_invoice text, p_unit_cents int, p_item text) returns void
language sql security definer set search_path = '' as $$
  update public.hy_usage set status = 'invoiced', invoice_item_id = p_item
   where invoice_id = p_invoice and unit_cents = p_unit_cents and status = 'invoicing'
$$;

-- Puts claimed reviews back so the next invoice picks them up (the invoice could not be changed).
create function public.hy_billing_release(p_invoice text) returns void
language sql security definer set search_path = '' as $$
  update public.hy_usage set status = 'pending', invoice_id = null where invoice_id = p_invoice and status = 'invoicing'
$$;

-- An invoice's outcome: 'paid', 'failed' (a payment attempt failed; Stripe will retry) or 'void'.
create function public.hy_billing_invoice_status(p_customer text, p_invoice text, p_outcome text) returns void
language plpgsql security definer set search_path = '' as $$
declare s uuid; n int;
begin
  select id into s from public.hy_sessions where stripe_customer_id = p_customer;
  if s is null then return; end if;
  if p_outcome = 'paid' then
    update public.hy_usage set status = 'paid' where invoice_id = p_invoice and status = 'invoiced';
    update public.hy_sessions set payment_failed_at = null where id = s;
  elsif p_outcome = 'failed' then
    update public.hy_sessions set payment_failed_at = coalesce(payment_failed_at, now()) where id = s;
  elsif p_outcome = 'void' then
    update public.hy_usage set status = 'void' where invoice_id = p_invoice and status in ('invoiced','invoicing');
    get diagnostics n = row_count;
    if n > 0 then
      insert into public.hy_audit (session_id, load_ref, actor, action, detail)
      values (s, 'Billing', 'Hitchyard', 'Invoice cancelled', format('%s additional reviews on invoice %s were not collected.', n, p_invoice));
    end if;
  else
    raise exception 'Unknown outcome %', p_outcome;
  end if;
end $$;

revoke execute on function
  public.hy_plan_terms(text), public.hy_period(public.hy_sessions), public.hy_record_review(uuid,bigint),
  public.hy_billing(uuid), public.hy_set_overage_authorization(uuid,int), public.hy_billing_target(uuid),
  public.hy_stripe_event_begin(text,text), public.hy_stripe_event_end(text,text,text),
  public.hy_billing_sync(text,text,uuid,text,text,timestamptz,timestamptz),
  public.hy_billing_claim(text,text), public.hy_billing_mark_invoiced(text,int,text),
  public.hy_billing_release(text), public.hy_billing_invoice_status(text,text,text)
from public, anon, authenticated;
grant execute on function
  public.hy_billing(uuid), public.hy_set_overage_authorization(uuid,int), public.hy_billing_target(uuid)
to authenticated;
grant execute on function
  public.hy_stripe_event_begin(text,text), public.hy_stripe_event_end(text,text,text),
  public.hy_billing_sync(text,text,uuid,text,text,timestamptz,timestamptz),
  public.hy_billing_claim(text,text), public.hy_billing_mark_invoiced(text,int,text),
  public.hy_billing_release(text), public.hy_billing_invoice_status(text,text,text)
to service_role;
