-- Email subscribers (people who opted in themselves) and the new-article email.
create table public.hy_subscribers (
  id bigint generated always as identity primary key,
  email text not null unique check (email = lower(email) and char_length(email) between 5 and 120),
  name text not null default '' check (char_length(name) <= 80),
  token uuid not null unique default gen_random_uuid(),
  source text not null default 'blog' check (char_length(source) <= 40),
  created_at timestamptz not null default now(),
  unsubscribed_at timestamptz
);
create table public.hy_digest_log (
  article_id bigint not null references public.hy_articles(id) on delete cascade,
  subscriber_id bigint not null references public.hy_subscribers(id) on delete cascade,
  sent_at timestamptz not null default now(),
  primary key (article_id, subscriber_id)
);
alter table public.hy_subscribers enable row level security;
alter table public.hy_digest_log enable row level security;
revoke all on public.hy_subscribers, public.hy_digest_log from anon, authenticated;

-- Switches gain "newsletter"; a text setting holds the mailing address printed in each email.
alter table public.hy_settings drop constraint hy_settings_key_check;
alter table public.hy_settings add constraint hy_settings_key_check check (key in ('confirmation','reminder','followup','digest','newsletter','address'));
alter table public.hy_settings add column value text not null default '' check (char_length(value) <= 200);

create or replace function public.hy_automation() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return jsonb_build_object('confirmation', public.hy_flag('confirmation'), 'reminder', public.hy_flag('reminder'),
    'followup', public.hy_flag('followup'), 'digest', public.hy_flag('digest'), 'newsletter', public.hy_flag('newsletter'),
    'address', coalesce((select value from public.hy_settings where venture = 'freight' and key = 'address'), ''),
    'subscribers', (select count(*) from public.hy_subscribers where unsubscribed_at is null));
end $$;

create or replace function public.hy_set_automation(p_key text, p_on boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_key not in ('confirmation','reminder','followup','digest','newsletter') then raise exception 'Unknown switch'; end if;
  insert into public.hy_settings(key, enabled) values (p_key, p_on)
  on conflict (venture, key) do update set enabled = excluded.enabled, updated_at = now();
end $$;

create function public.hy_set_address(p_text text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  insert into public.hy_settings(key, enabled, value) values ('address', true, left(trim(coalesce(p_text,'')), 200))
  on conflict (venture, key) do update set value = excluded.value, updated_at = now();
end $$;

-- Public: someone ticks the box or uses the form.
create function public.hy_subscribe(p_name text, p_email text, p_source text default 'blog', p_website text default '') returns void
language plpgsql security definer set search_path = '' as $$
declare e text := lower(trim(coalesce(p_email,'')));
begin
  if coalesce(p_website,'') <> '' then return; end if;
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or char_length(e) > 120 then raise exception 'Enter a valid email address'; end if;
  insert into public.hy_subscribers(email, name, source) values (e, left(trim(coalesce(p_name,'')), 80), left(coalesce(nullif(p_source,''),'blog'), 40))
  on conflict (email) do update set unsubscribed_at = null;
end $$;

create function public.hy_unsubscribe(p_token uuid) returns boolean
language plpgsql security definer set search_path = '' as $$
declare n int;
begin
  update public.hy_subscribers set unsubscribed_at = coalesce(unsubscribed_at, now()) where token = p_token;
  get diagnostics n = row_count;
  return n > 0;
end $$;

-- Service: articles published in the last 14 days that active subscribers who joined before publication have not received.
-- Nothing is sent without the switch on and a mailing address.
create function public.hy_digest_due() returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when not public.hy_flag('newsletter') then jsonb_build_object('status', 'off', 'items', '[]'::jsonb)
    when coalesce((select value from public.hy_settings where venture = 'freight' and key = 'address'), '') = '' then jsonb_build_object('status', 'needs address', 'items', '[]'::jsonb)
    else jsonb_build_object('status', 'ok',
      'address', (select value from public.hy_settings where venture = 'freight' and key = 'address'),
      'items', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'slug', a.slug, 'title', a.title, 'summary', a.summary,
        'subscribers', (select jsonb_agg(jsonb_build_object('id', s.id, 'email', s.email, 'name', s.name, 'token', s.token))
          from (select * from public.hy_subscribers s where s.unsubscribed_at is null and s.created_at <= a.published_at
                  and not exists (select 1 from public.hy_digest_log l where l.article_id = a.id and l.subscriber_id = s.id)
                order by s.id limit 100) s)))
        from public.hy_articles a where a.status = 'published' and a.published_at > now() - interval '14 days'
          and exists (select 1 from public.hy_subscribers s where s.unsubscribed_at is null and s.created_at <= a.published_at
                        and not exists (select 1 from public.hy_digest_log l where l.article_id = a.id and l.subscriber_id = s.id))), '[]'::jsonb))
  end
$$;

create function public.hy_digest_mark(p_article bigint, p_ids bigint[]) returns void
language sql security definer set search_path = '' as $$
  insert into public.hy_digest_log(article_id, subscriber_id) select p_article, unnest(p_ids) on conflict do nothing
$$;

revoke execute on function public.hy_set_address(text), public.hy_subscribe(text,text,text,text), public.hy_unsubscribe(uuid),
  public.hy_digest_due(), public.hy_digest_mark(bigint, bigint[]) from public, anon, authenticated;
grant execute on function public.hy_set_address(text) to authenticated;
grant execute on function public.hy_subscribe(text,text,text,text), public.hy_unsubscribe(uuid) to anon, authenticated;
grant execute on function public.hy_digest_due(), public.hy_digest_mark(bigint, bigint[]) to service_role;

-- Newsletters the owner writes (recaps, spotlights, new members, whatever matters). Sending is a deliberate click.
create table public.hy_newsletters (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  subject text not null check (char_length(subject) between 3 and 150),
  body text not null check (char_length(body) between 20 and 20000),
  status text not null default 'draft' check (status in ('draft','queued','sent')),
  test_requested boolean not null default false,
  created_at timestamptz not null default now(),
  sent_at timestamptz
);
create table public.hy_newsletter_log (
  newsletter_id bigint not null references public.hy_newsletters(id) on delete cascade,
  subscriber_id bigint not null references public.hy_subscribers(id) on delete cascade,
  primary key (newsletter_id, subscriber_id)
);
alter table public.hy_newsletters enable row level security;
alter table public.hy_newsletter_log enable row level security;
revoke all on public.hy_newsletters, public.hy_newsletter_log from anon, authenticated;

create function public.hy_newsletters_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', n.id, 'subject', n.subject, 'body', n.body, 'status', n.status,
      'test_requested', n.test_requested, 'sent_at', n.sent_at,
      'delivered', (select count(*) from public.hy_newsletter_log l where l.newsletter_id = n.id)) order by n.id desc)
    from public.hy_newsletters n where n.venture = 'freight'), '[]');
end $$;

create function public.hy_save_newsletter(p jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if (p->>'id') is null then
    insert into public.hy_newsletters(subject, body) values (left(trim(p->>'subject'),150), trim(p->>'body'));
  else
    update public.hy_newsletters set subject = left(trim(p->>'subject'),150), body = trim(p->>'body')
     where id = (p->>'id')::bigint and venture = 'freight' and status = 'draft';
  end if;
end $$;

-- action: 'test' (email me a copy), 'send' (queue for all active subscribers), 'delete' (drafts only)
create function public.hy_newsletter_action(p_id bigint, p_action text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_action = 'test' then update public.hy_newsletters set test_requested = true where id = p_id and venture = 'freight';
  elsif p_action = 'send' then update public.hy_newsletters set status = 'queued' where id = p_id and venture = 'freight' and status = 'draft';
  elsif p_action = 'delete' then delete from public.hy_newsletters where id = p_id and venture = 'freight' and status = 'draft';
  else raise exception 'Unknown action'; end if;
end $$;

-- Service: the next thing to email. Needs the newsletter switch on and a mailing address.
create function public.hy_newsletter_due() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare n public.hy_newsletters; addr text; subs jsonb; is_test boolean := false;
begin
  if not public.hy_flag('newsletter') then return jsonb_build_object('status', 'off'); end if;
  select value into addr from public.hy_settings where venture = 'freight' and key = 'address';
  if coalesce(addr,'') = '' then return jsonb_build_object('status', 'needs address'); end if;
  select * into n from public.hy_newsletters where venture = 'freight' and test_requested order by id limit 1;
  if n.id is not null then
    update public.hy_newsletters set test_requested = false where id = n.id;
    return jsonb_build_object('status', 'ok', 'test', true, 'address', addr, 'newsletter', jsonb_build_object('id', n.id, 'subject', n.subject, 'body', n.body), 'subscribers', '[]'::jsonb);
  end if;
  select * into n from public.hy_newsletters where venture = 'freight' and status = 'queued' order by id limit 1;
  if n.id is null then return jsonb_build_object('status', 'ok', 'newsletter', null); end if;
  select jsonb_agg(jsonb_build_object('id', s.id, 'email', s.email, 'name', s.name, 'token', s.token)) into subs
    from (select * from public.hy_subscribers s where s.unsubscribed_at is null
            and not exists (select 1 from public.hy_newsletter_log l where l.newsletter_id = n.id and l.subscriber_id = s.id) order by s.id limit 100) s;
  if subs is null then
    update public.hy_newsletters set status = 'sent', sent_at = now() where id = n.id;
    return jsonb_build_object('status', 'ok', 'newsletter', null);
  end if;
  return jsonb_build_object('status', 'ok', 'address', addr, 'newsletter', jsonb_build_object('id', n.id, 'subject', n.subject, 'body', n.body), 'subscribers', subs);
end $$;

create function public.hy_newsletter_mark(p_id bigint, p_ids bigint[]) returns void
language sql security definer set search_path = '' as $$
  insert into public.hy_newsletter_log(newsletter_id, subscriber_id) select p_id, unnest(p_ids) on conflict do nothing
$$;

revoke execute on function public.hy_newsletters_list(), public.hy_save_newsletter(jsonb), public.hy_newsletter_action(bigint, text),
  public.hy_newsletter_due(), public.hy_newsletter_mark(bigint, bigint[]) from public, anon, authenticated;
grant execute on function public.hy_newsletters_list(), public.hy_save_newsletter(jsonb), public.hy_newsletter_action(bigint, text) to authenticated;
grant execute on function public.hy_newsletter_due(), public.hy_newsletter_mark(bigint, bigint[]) to service_role;
