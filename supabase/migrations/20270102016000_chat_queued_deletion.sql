-- Serialize with Start, the worker claim and queued edits. A selection can
-- span the opening, inbox rows and existing transcript messages.
create function public.delete_queued_messages(
  p_chat uuid, p_opening jsonb, p_lines jsonb, p_ids text[]
) returns jsonb language plpgsql set search_path = '' as $$
declare
  held public.chats;
  line record;
  removed integer;
  prefix text;
begin
  select * into held from public.chats
    where id = p_chat and user_id = auth.uid() and mode = 'chat'
      and state in ('waiting', 'new')
    for update;
  if not found or p_lines is null or
     (p_opening is null and jsonb_array_length(p_lines) = 0) then
    raise exception 'Missing chat or selection' using errcode = '22023';
  end if;

  if p_opening is not null then
    -- The upload can add dimensions after the optimistic bubble appeared.
    if held.prompt is distinct from p_opening->>'prompt'
       or held.preface is distinct from p_opening->>'preface'
       or jsonb_path_query_array(coalesce(held.files, '[]'), '$[*].key')
          is distinct from p_opening->'keys' then
      raise exception 'Opening changed' using errcode = '22023';
    end if;
    if held.preface is not null or held.task_uuid is not null then
      -- A task's own description is still needed at launch.
      prefix := btrim(held.preface) || E'\n\n';
      if coalesce(btrim(held.preface), '') = '' or not starts_with(held.prompt, prefix) then
        raise exception 'Task details are not a message' using errcode = '22023';
      end if;
      held.prompt := substr(held.prompt, length(prefix) + 1);
      held.preface := '';
    else
      held.prompt := '';
    end if;
    held.files := null;
  end if;

  for line in select * from jsonb_to_recordset(p_lines)
    as wanted(key text, data text, version integer)
  loop
    delete from public.chat_in
      where chat_id = p_chat and user_id = auth.uid() and kind = 'line'
        and key = line.key and key not like 'limit%' and sender is null
        and coalesce(data, '') = line.data and edit_version = line.version
        and delivery_owner is null and not delivery_started and delivery_issue is null;
    get diagnostics removed = row_count;
    if removed <> 1 then
      raise exception 'Message unavailable' using errcode = '22023';
    end if;
  end loop;

  if cardinality(p_ids) > 0 then
    perform public.delete_chat_messages(p_chat, p_ids);
  end if;
  update public.chats c set prompt = held.prompt, preface = held.preface,
    files = held.files,
    first_message_excerpt = case when c.first_message_seq is null then (
      select left(btrim(regexp_replace(i.data, '[[:space:]]+', ' ', 'g')), 240)
      from public.chat_in i
      where i.chat_id = p_chat and i.kind = 'line' and i.data ~ '[^[:space:]]'
        and i.sender->>'event' is null and coalesce(i.key, '') not like 'limit%'
        and i.delivery_issue is null
      order by i.delivery_order limit 1
    ) else c.first_message_excerpt end
    where c.id = p_chat returning * into held;
  return jsonb_build_object('prompt', held.prompt, 'preface', held.preface,
    'first_message_excerpt', held.first_message_excerpt);
end;
$$;

revoke all on function public.delete_queued_messages(uuid, jsonb, jsonb, text[]) from public, anon;
grant execute on function public.delete_queued_messages(uuid, jsonb, jsonb, text[]) to authenticated;
