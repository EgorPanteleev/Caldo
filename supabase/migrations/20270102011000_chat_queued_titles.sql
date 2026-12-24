-- A held chat can wait indefinitely before its worker writes chat_items.
-- Give every device the first accepted line in the same commit as Send.
-- Leave first_message_seq null so the transcript still settles the order.
create function public.chat_in_keep_first_message()
returns trigger language plpgsql set search_path = '' as $$
begin
  with first_lines as (
    select distinct on (i.chat_id) i.chat_id, i.data
    from new_input i
    where i.kind = 'line' and i.data ~ '[^[:space:]]'
      and i.sender->>'event' is null and coalesce(i.key, '') not like 'limit%'
      and i.delivery_issue is null
    order by i.chat_id, i.delivery_order
  )
  update public.chats c
    set first_message_excerpt = left(
      btrim(regexp_replace(l.data, '[[:space:]]+', ' ', 'g')), 240
    )
    from first_lines l
    where c.id = l.chat_id and c.mode = 'chat'
      and c.title !~ '[^[:space:]]' and c.prompt !~ '[^[:space:]]'
      and c.first_message_excerpt is null and c.first_message_seq is null;
  return null;
end;
$$;

create trigger chat_in_keep_first_message
  after insert on public.chat_in
  referencing new table as new_input
  for each statement execute function public.chat_in_keep_first_message();

-- Include messages already waiting for Start when this migration runs.
with first_lines as (
  select distinct on (i.chat_id) i.chat_id, i.data
  from public.chat_in i
  where i.kind = 'line' and i.data ~ '[^[:space:]]'
    and i.sender->>'event' is null and coalesce(i.key, '') not like 'limit%'
    and i.delivery_issue is null
  order by i.chat_id, i.delivery_order
)
update public.chats c
  set first_message_excerpt = left(
    btrim(regexp_replace(l.data, '[[:space:]]+', ' ', 'g')), 240
  )
  from first_lines l
  where c.id = l.chat_id and c.mode = 'chat'
    and c.title !~ '[^[:space:]]' and c.prompt !~ '[^[:space:]]'
    and c.first_message_excerpt is null and c.first_message_seq is null;
