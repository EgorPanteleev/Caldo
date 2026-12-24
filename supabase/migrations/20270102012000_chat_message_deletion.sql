-- Workers recover positions by item ID and can replay a write. Keep an
-- empty note at that position, including on an upsert from an older worker.
create function public.keep_deleted_chat_message()
returns trigger language plpgsql set search_path = '' as $$
begin
  return old;
end;
$$;

create trigger keep_deleted_chat_message
before update on public.chat_items
for each row when (old.kind = 'note' and old.body = '{"deleted":true}'::jsonb)
execute function public.keep_deleted_chat_message();

create function public.delete_chat_messages(p_chat uuid, p_ids text[])
returns void language plpgsql security invoker set search_path = '' as $$
declare
  first_seq integer;
  changed integer;
begin
  select first_message_seq into first_seq from public.chats
    where id = p_chat and user_id = auth.uid() for no key update;
  if not found or coalesce(cardinality(p_ids), 0) = 0 then
    raise exception 'Missing chat or selection' using errcode = '22023';
  end if;

  update public.chat_items
    set kind = 'note', body = '{"deleted":true}', reaction = null
    where chat_id = p_chat and id = any(p_ids)
      and (kind in ('text', 'user') or (kind = 'note' and body = '{"deleted":true}'));
  get diagnostics changed = row_count;
  if changed <> cardinality(p_ids) then
    raise exception 'Message unavailable' using errcode = '22023';
  end if;

  -- Refresh the generated name only when its source was selected.
  if exists (select 1 from public.chat_items
             where chat_id = p_chat and seq = first_seq and id = any(p_ids)) then
    update public.chats set (first_message_seq, first_message_excerpt) = (
      select seq, left(btrim(regexp_replace(body->>'text', '[[:space:]]+', ' ', 'g')), 240)
      from public.chat_items
      where chat_id = p_chat and kind = 'user' and body->>'text' ~ '[^[:space:]]'
        and body->'sender'->>'event' is null and body->>'edit' is null
        and id not like 'ulimit%'
      order by seq, id limit 1
    ) where id = p_chat;
  end if;
  -- Other devices recount unreads on a change of activity.
  update public.chats set updated_at = clock_timestamp() where id = p_chat;
end;
$$;

revoke all on function public.delete_chat_messages(uuid, text[]) from public, anon;
grant execute on function public.delete_chat_messages(uuid, text[]) to authenticated;
