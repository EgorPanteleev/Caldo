-- Keep a bounded fallback on the chat row so the list can show it without
-- fetching transcripts. Retain the sequence so a delayed first item can
-- take precedence over a later one that reached the database first.
alter table public.chats
  add column first_message_excerpt text,
  add column first_message_seq integer;

create function public.chat_items_keep_first_message()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  with first_messages as (
    select distinct on (i.chat_id) i.chat_id, i.seq,
      left(btrim(regexp_replace(i.body->>'text', '[[:space:]]+', ' ', 'g')), 240) as excerpt
    from new_items i
    where i.kind = 'user' and i.body->>'text' ~ '[^[:space:]]'
      and i.body->'sender'->>'event' is null and i.body->>'edit' is null
      and i.id not like 'ulimit%'
    order by i.chat_id, i.seq, i.id
  )
  update public.chats c
    set first_message_excerpt = m.excerpt, first_message_seq = m.seq
    from first_messages m
    where c.id = m.chat_id
      and (c.first_message_seq is null or m.seq < c.first_message_seq);
  return null;
end;
$$;

create trigger chat_items_keep_first_message
  after insert on public.chat_items
  referencing new table as new_items
  for each statement execute function public.chat_items_keep_first_message();

with first_messages as (
  select distinct on (i.chat_id) i.chat_id, i.seq, i.body->>'text' as message
  from public.chat_items i
  where i.kind = 'user' and i.body->>'text' ~ '[^[:space:]]'
    and i.body->'sender'->>'event' is null and i.body->>'edit' is null
    and i.id not like 'ulimit%'
  order by i.chat_id, i.seq, i.id
)
update public.chats c
  set first_message_excerpt = left(
        btrim(regexp_replace(m.message, '[[:space:]]+', ' ', 'g')), 240
      ),
      first_message_seq = m.seq
  from first_messages m
  where c.id = m.chat_id
    and (c.first_message_seq is null or m.seq < c.first_message_seq);
