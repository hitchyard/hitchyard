-- Hitchyard: freight exception workflow (prototype, fictional data only).
-- All tables are closed to the public key. The browser reaches them only through
-- the hy_ functions at the bottom, each scoped to one private demo session id.

create table public.hy_sessions (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now()
);

create table public.hy_loads (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.hy_sessions(id),
  ref text not null,
  lane text not null,
  carrier text not null,
  unique (session_id, ref)
);

create table public.hy_documents (
  id bigint generated always as identity primary key,
  load_id bigint not null references public.hy_loads(id),
  doc_type text not null check (doc_type in ('rate_confirmation','bol','check_in','pod','invoice')),
  body text not null check (char_length(body) between 1 and 4000),
  fields jsonb not null default '{}',
  received_at timestamptz not null default now()
);
create index on public.hy_documents (load_id);

create table public.hy_exceptions (
  id bigint generated always as identity primary key,
  load_id bigint not null references public.hy_loads(id),
  code text not null,
  severity text not null check (severity in ('high','medium')),
  title text not null,
  detail text not null,
  recommendation text not null,
  status text not null default 'open' check (status in ('open','approved','rejected','cleared')),
  decided_by text,
  decision_note text,
  decided_at timestamptz,
  created_at timestamptz not null default now()
);
create unique index hy_one_open_per_code on public.hy_exceptions (load_id, code) where status = 'open';
create index on public.hy_exceptions (load_id);

create table public.hy_audit (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.hy_sessions(id),
  load_ref text not null,
  actor text not null,
  action text not null,
  detail text not null,
  at timestamptz not null default now()
);
create index on public.hy_audit (session_id, id);

alter table public.hy_sessions enable row level security;
alter table public.hy_loads enable row level security;
alter table public.hy_documents enable row level security;
alter table public.hy_exceptions enable row level security;
alter table public.hy_audit enable row level security;
revoke all on public.hy_sessions, public.hy_loads, public.hy_documents,
  public.hy_exceptions, public.hy_audit from anon, authenticated;

create function public.hy_audit_is_append_only() returns trigger
language plpgsql set search_path = '' as $$
begin
  raise exception 'The audit log is append-only';
end $$;
create trigger hy_audit_no_change before update or delete on public.hy_audit
  for each row execute function public.hy_audit_is_append_only();
create trigger hy_audit_no_truncate before truncate on public.hy_audit
  for each statement execute function public.hy_audit_is_append_only();

-- Step 2: read "Label: value" lines into fields.
create function public.hy_extract(p_body text) returns jsonb
language sql immutable set search_path = '' as $$
  select coalesce(jsonb_object_agg(
           replace(lower(trim(m[1])), ' ', '_'), trim(m[2])), '{}'::jsonb)
  from regexp_split_to_table(p_body, E'\n') as line,
       lateral regexp_match(line, '^\s*([A-Za-z][A-Za-z ]{0,30}?)\s*:\s*(\S.*?)\s*$') as m
  where m is not null
$$;

create function public.hy_num(p text) returns numeric
language sql immutable set search_path = '' as $$
  select replace(substring(p from '[0-9][0-9,]{0,14}(?:\.[0-9]{1,4})?'), ',', '')::numeric
$$;

create function public.hy_time(p text) returns timestamp
language plpgsql stable set search_path = '' as $$
begin
  if p !~ '^\d{4}-\d{2}-\d{2} \d{1,2}:\d{2}' then return null; end if;
  return substring(p from '^\d{4}-\d{2}-\d{2} \d{1,2}:\d{2}')::timestamp;
exception when others then return null;
end $$;

-- Latest value of a field across one document type on a load.
create function public.hy_field(p_load bigint, p_type text, p_key text) returns text
language sql stable set search_path = '' as $$
  select fields ->> p_key from public.hy_documents
  where load_id = p_load and doc_type = p_type and fields ? p_key
  order by id desc limit 1
$$;

-- Steps 3 to 5: find problems, compare to the rules, recommend an action.
create function public.hy_run_checks(p_load bigint) returns void
language plpgsql set search_path = '' as $$
declare
  l public.hy_loads;
  found jsonb := '[]';
  f jsonb;
  state text; appt timestamp; seen timestamp;
  agreed numeric; billed numeric; rc_wt numeric; bol_wt numeric;
  wrong text; has_bol boolean; has_pod boolean; has_rc boolean;
begin
  select * into l from public.hy_loads where id = p_load;
  select exists(select 1 from public.hy_documents where load_id = p_load and doc_type = 'bol'),
         exists(select 1 from public.hy_documents where load_id = p_load and doc_type = 'pod'),
         exists(select 1 from public.hy_documents where load_id = p_load and doc_type = 'rate_confirmation')
    into has_bol, has_pod, has_rc;

  state := lower(coalesce(public.hy_field(p_load, 'check_in', 'status'), ''));
  appt   := public.hy_time(public.hy_field(p_load, 'rate_confirmation', 'delivery_appointment'));
  seen   := public.hy_time(coalesce(public.hy_field(p_load, 'check_in', 'arrived'),
                                    public.hy_field(p_load, 'check_in', 'eta')));
  agreed := public.hy_num(public.hy_field(p_load, 'rate_confirmation', 'rate'));
  billed := public.hy_num(public.hy_field(p_load, 'invoice', 'amount'));
  rc_wt  := public.hy_num(public.hy_field(p_load, 'rate_confirmation', 'weight'));
  bol_wt := public.hy_num(public.hy_field(p_load, 'bol', 'weight'));

  select string_agg(distinct fields ->> 'load', ', ') into wrong
  from public.hy_documents
  where load_id = p_load and fields ? 'load' and upper(fields ->> 'load') <> upper(l.ref);

  if not has_rc or appt is null or agreed is null then
    found := found || jsonb_build_object('code','NO_BASELINE','severity','medium',
      'title','Rate confirmation missing or unreadable',
      'detail','The agreed rate or delivery appointment could not be read, so some checks cannot run.',
      'recommendation','Attach a rate confirmation with "Rate:" and "Delivery appointment:" lines.');
  end if;
  if wrong is not null then
    found := found || jsonb_build_object('code','WRONG_LOAD','severity','high',
      'title','Document belongs to another load',
      'detail', format('A document on %s refers to load %s.', l.ref, wrong),
      'recommendation','Hold billing. Move the document to the right load and ask the sender to confirm.');
  end if;
  if state ~ '(in transit|delivered|picked up)' and not has_bol then
    found := found || jsonb_build_object('code','MISSING_BOL','severity','medium',
      'title','Bill of lading missing',
      'detail', format('Carrier reports "%s" but no BOL is on file.', state),
      'recommendation', format('Send to %s: "Please send the signed bill of lading for load %s today."', l.carrier, l.ref));
  end if;
  if state like '%delivered%' and not has_pod then
    found := found || jsonb_build_object('code','MISSING_POD','severity','high',
      'title','Proof of delivery missing',
      'detail', format('%s is reported delivered but there is no POD, so it cannot be invoiced.', l.ref),
      'recommendation', format('Send to %s: "Load %s shows delivered. Please send the signed POD by end of day so we can process payment."', l.carrier, l.ref));
  end if;
  if has_pod and public.hy_field(p_load, 'pod', 'signed_by') is null then
    found := found || jsonb_build_object('code','UNSIGNED_POD','severity','high',
      'title','Proof of delivery is not signed',
      'detail','The POD has no "Signed by:" name.',
      'recommendation', format('Ask %s for a POD signed by the receiver of load %s.', l.carrier, l.ref));
  end if;
  if appt is not null and seen is not null and seen > appt + interval '30 minutes' then
    found := found || jsonb_build_object('code','LATE','severity','high',
      'title','Delivery is late against the appointment',
      'detail', format('Appointment %s, carrier time %s (30 minute grace).', to_char(appt,'Mon DD HH24:MI'), to_char(seen,'Mon DD HH24:MI')),
      'recommendation', format('Call the receiver to move the appointment for %s, then tell the customer the new time.', l.ref));
  end if;
  if agreed is not null and billed is not null and abs(billed - agreed) > 0.005 then
    found := found || jsonb_build_object('code','RATE_MISMATCH','severity','high',
      'title','Invoice does not match the agreed rate',
      'detail', format('Agreed $%s, invoiced $%s.', to_char(agreed,'FM999,999,990.00'), to_char(billed,'FM999,999,990.00')),
      'recommendation', format('Do not pay. Ask %s to reissue at $%s or send written approval for the difference.', l.carrier, to_char(agreed,'FM999,999,990.00')));
  end if;
  if rc_wt > 0 and bol_wt is not null and abs(bol_wt - rc_wt) / rc_wt > 0.02 then
    found := found || jsonb_build_object('code','WEIGHT_MISMATCH','severity','medium',
      'title','BOL weight differs from rate confirmation',
      'detail', format('Rate confirmation %s lbs, BOL %s lbs (over 2%%).', rc_wt, bol_wt),
      'recommendation','Ask for the scale ticket and check whether the rate or equipment needs to change.');
  end if;

  for f in select * from jsonb_array_elements(found) loop
    update public.hy_exceptions e set detail = f->>'detail', recommendation = f->>'recommendation'
      where e.load_id = p_load and e.code = f->>'code' and e.status = 'open';
    -- A decision already made on the same facts is not asked again.
    if not exists (select 1 from public.hy_exceptions e
                   where e.load_id = p_load and e.code = f->>'code'
                     and e.status <> 'cleared' and e.detail = f->>'detail') then
      insert into public.hy_exceptions (load_id, code, severity, title, detail, recommendation)
      values (p_load, f->>'code', f->>'severity', f->>'title', f->>'detail', f->>'recommendation')
      on conflict (load_id, code) where status = 'open' do nothing;
      insert into public.hy_audit (session_id, load_ref, actor, action, detail)
      values (l.session_id, l.ref, 'Hitchyard', 'Flagged: ' || (f->>'title'), f->>'detail');
    end if;
  end loop;

  with gone as (
    update public.hy_exceptions e set status = 'cleared'
    where e.load_id = p_load and e.status = 'open'
      and not exists (select 1 from jsonb_array_elements(found) x where x->>'code' = e.code)
    returning e.title)
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  select l.session_id, l.ref, 'Hitchyard', 'Cleared: ' || title, 'New information resolved this.' from gone;
end $$;

-- Step 1: receive a document. Internal; the public wrapper checks the session.
create function public.hy_ingest(p_load bigint, p_type text, p_body text) returns void
language plpgsql set search_path = '' as $$
declare l public.hy_loads; v jsonb := public.hy_extract(p_body);
begin
  select * into l from public.hy_loads where id = p_load;
  insert into public.hy_documents (load_id, doc_type, body, fields) values (p_load, p_type, p_body, v);
  insert into public.hy_audit (session_id, load_ref, actor, action, detail)
  values (l.session_id, l.ref, 'Hitchyard', 'Received ' || replace(p_type, '_', ' '),
          'Fields read: ' || coalesce((select string_agg(k, ', ') from jsonb_object_keys(v) k), 'none'));
  perform public.hy_run_checks(p_load);
end $$;

create function public.hy_board(p_session uuid) returns jsonb
language sql stable set search_path = '' as $$
  select jsonb_build_object(
    'loads', coalesce((select jsonb_agg(jsonb_build_object(
        'id', l.id, 'ref', l.ref, 'lane', l.lane, 'carrier', l.carrier,
        'documents', coalesce((select jsonb_agg(to_jsonb(d) - 'load_id' order by d.id)
                               from public.hy_documents d where d.load_id = l.id), '[]'),
        'exceptions', coalesce((select jsonb_agg(to_jsonb(e) - 'load_id' order by e.id)
                               from public.hy_exceptions e where e.load_id = l.id), '[]')
      ) order by l.ref) from public.hy_loads l where l.session_id = p_session), '[]'),
    'audit', coalesce((select jsonb_agg(to_jsonb(a) - 'session_id' order by a.id desc)
                       from public.hy_audit a where a.session_id = p_session), '[]'))
$$;

-- Public functions --------------------------------------------------------

create function public.hy_start_demo() returns uuid
language plpgsql security definer set search_path = '' as $$
declare s uuid; a bigint; b bigint; c bigint; d bigint;
begin
  if (select count(*) from public.hy_sessions where created_at > now() - interval '1 hour') >= 100 then
    raise exception 'The demo is busy. Try again in an hour.';
  end if;
  insert into public.hy_sessions default values returning id into s;
  insert into public.hy_loads (session_id, ref, lane, carrier)
    values (s,'HY-1001','Salt Lake City, UT to Boise, ID','Example Carrier A') returning id into a;
  insert into public.hy_loads (session_id, ref, lane, carrier)
    values (s,'HY-1002','Ogden, UT to Denver, CO','Example Carrier B') returning id into b;
  insert into public.hy_loads (session_id, ref, lane, carrier)
    values (s,'HY-1003','Provo, UT to Las Vegas, NV','Example Carrier C') returning id into c;
  insert into public.hy_loads (session_id, ref, lane, carrier)
    values (s,'HY-1004','Logan, UT to Reno, NV','Example Carrier D') returning id into d;

  perform public.hy_ingest(a,'rate_confirmation',E'Load: HY-1001\nRate: $1,850.00\nWeight: 38,000 lbs\nDelivery appointment: 2026-12-11 14:00');
  perform public.hy_ingest(a,'bol',E'Load: HY-1001\nShipper: Sample Foods\nWeight: 38,120 lbs');
  perform public.hy_ingest(a,'check_in',E'Load: HY-1001\nStatus: delivered\nArrived: 2026-12-11 13:40\nNote: Empty and rolling');

  perform public.hy_ingest(b,'rate_confirmation',E'Load: HY-1002\nRate: $2,450.00\nWeight: 41,500 lbs\nDelivery appointment: 2026-12-14 09:00');
  perform public.hy_ingest(b,'bol',E'Load: HY-1002\nShipper: Sample Building Supply\nWeight: 41,500 lbs');
  perform public.hy_ingest(b,'check_in',E'Load: HY-1002\nStatus: in transit\nETA: 2026-12-14 13:15\nNote: Chains required near Vail');

  perform public.hy_ingest(c,'rate_confirmation',E'Load: HY-1003\nRate: $1,200.00\nWeight: 22,000 lbs\nDelivery appointment: 2026-12-10 10:00');
  perform public.hy_ingest(c,'bol',E'Load: HY-1003\nShipper: Sample Fixtures\nWeight: 24,300 lbs');
  perform public.hy_ingest(c,'pod',E'Load: HY-1003\nSigned by: R. Sample');
  perform public.hy_ingest(c,'check_in',E'Load: HY-1003\nStatus: delivered\nArrived: 2026-12-10 09:50');
  perform public.hy_ingest(c,'invoice',E'Load: HY-1003\nAmount: $1,375.00');

  perform public.hy_ingest(d,'rate_confirmation',E'Load: HY-1004\nRate: $1,600.00\nWeight: 30,000 lbs\nDelivery appointment: 2026-12-09 15:00');
  perform public.hy_ingest(d,'bol',E'Load: HY-1004\nShipper: Sample Paper Co\nWeight: 30,000 lbs');
  perform public.hy_ingest(d,'pod',E'Load: HY-1004\nSigned by: T. Sample');
  perform public.hy_ingest(d,'check_in',E'Load: HY-1004\nStatus: delivered\nArrived: 2026-12-09 14:30');
  perform public.hy_ingest(d,'invoice',E'Load: HY-1004\nAmount: $1,600.00');
  return s;
end $$;

create function public.hy_get_board(p_session uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.hy_sessions where id = p_session) then
    raise exception 'Unknown demo session';
  end if;
  return public.hy_board(p_session);
end $$;

create function public.hy_add_document(p_session uuid, p_load_id bigint, p_doc_type text, p_body text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  perform 1 from public.hy_loads where id = p_load_id and session_id = p_session for update;
  if not found then raise exception 'Unknown load'; end if;
  if (select count(*) from public.hy_documents where load_id = p_load_id) >= 20 then
    raise exception 'This demo load already has 20 documents';
  end if;
  if coalesce(trim(p_body), '') = '' or char_length(p_body) > 4000 then
    raise exception 'Document text must be 1 to 4000 characters';
  end if;
  perform public.hy_ingest(p_load_id, p_doc_type, p_body);
  return public.hy_board(p_session);
end $$;

-- Steps 6 and 7: a person decides, and the decision is logged.
create function public.hy_decide(p_session uuid, p_exception_id bigint, p_decision text, p_name text, p_note text default '')
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r record; who text := trim(coalesce(p_name,'')); why text := trim(coalesce(p_note,''));
begin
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
  return public.hy_board(p_session);
end $$;

revoke execute on function
  public.hy_audit_is_append_only(), public.hy_extract(text), public.hy_num(text), public.hy_time(text),
  public.hy_field(bigint,text,text), public.hy_run_checks(bigint), public.hy_ingest(bigint,text,text),
  public.hy_board(uuid), public.hy_start_demo(), public.hy_get_board(uuid),
  public.hy_add_document(uuid,bigint,text,text), public.hy_decide(uuid,bigint,text,text,text)
from public, anon, authenticated;

grant execute on function
  public.hy_start_demo(), public.hy_get_board(uuid),
  public.hy_add_document(uuid,bigint,text,text), public.hy_decide(uuid,bigint,text,text,text)
to anon, authenticated;
