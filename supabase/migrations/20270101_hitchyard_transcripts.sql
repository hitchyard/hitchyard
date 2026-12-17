-- Call transcripts (owner-only, never public), links from queue items to their source, and a "heard again" count.
create table public.hy_transcripts (
  id bigint generated always as identity primary key,
  venture text not null default 'freight',
  roundtable_id bigint references public.hy_roundtables(id) on delete set null,
  title text not null check (char_length(title) between 3 and 140),
  held_on date not null default current_date,
  body text not null check (char_length(body) between 20 and 200000),
  status text not null default 'new' check (status in ('new','processed')),
  created_at timestamptz not null default now(),
  processed_at timestamptz
);
alter table public.hy_transcripts enable row level security;
revoke all on public.hy_transcripts from anon, authenticated;
alter table public.hy_topics
  add column transcript_id bigint references public.hy_transcripts(id) on delete set null,
  add column article_id bigint references public.hy_articles(id) on delete set null,
  add column mentions int not null default 1 check (mentions >= 1);

create function public.hy_transcripts_list() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', t.id, 'title', t.title, 'held_on', t.held_on, 'status', t.status,
      'roundtable_id', t.roundtable_id, 'words', array_length(regexp_split_to_array(trim(t.body), '\s+'), 1),
      'entries', (select count(*) from public.hy_topics q where q.transcript_id = t.id)) order by t.held_on desc, t.id desc)
    from public.hy_transcripts t where t.venture = 'freight'), '[]');
end $$;

create function public.hy_save_transcript(p jsonb) returns bigint
language plpgsql security definer set search_path = '' as $$
declare new_id bigint;
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  insert into public.hy_transcripts(title, held_on, roundtable_id, body)
  values (left(trim(p->>'title'),140), coalesce(nullif(p->>'held_on','')::date, current_date), nullif(p->>'roundtable_id','')::bigint, trim(p->>'body'))
  returning id into new_id;
  return new_id;
end $$;

create function public.hy_set_transcript(p_id bigint, p_status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  if p_status not in ('new','processed') then raise exception 'Unknown status'; end if;
  update public.hy_transcripts set status = p_status, processed_at = case when p_status = 'processed' then now() end
   where id = p_id and venture = 'freight';
end $$;

create function public.hy_delete_transcript(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  delete from public.hy_transcripts where id = p_id and venture = 'freight';
end $$;

-- "I heard this again": repetition is what makes a problem worth acting on.
create function public.hy_topic_heard(p_id bigint) returns void
language plpgsql security definer set search_path = '' as $$
begin
  if public.hy_owner() is null then raise exception 'Not allowed'; end if;
  update public.hy_topics set mentions = mentions + 1 where id = p_id and venture = 'freight';
end $$;

revoke execute on function public.hy_transcripts_list(), public.hy_save_transcript(jsonb), public.hy_set_transcript(bigint, text),
  public.hy_delete_transcript(bigint), public.hy_topic_heard(bigint) from public, anon, authenticated;
grant execute on function public.hy_transcripts_list(), public.hy_save_transcript(jsonb), public.hy_set_transcript(bigint, text),
  public.hy_delete_transcript(bigint), public.hy_topic_heard(bigint) to authenticated;
