-- Decide under the same row lock as the worker's claim. A Stop sent while
-- the original Start write is still in flight keeps its separate early marker.
create function public.stop_chat_opening(p_chat uuid, p_key text)
returns jsonb language plpgsql set search_path = '' as $$
declare
  current_state text;
  changed timestamptz;
begin
  -- Match the lock order of an incoming line and its title update.
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || p_chat::text, 0));
  -- A concurrent send may already hold a key-share lock for its receipt.
  select state into current_state from public.chats
    where id = p_chat and user_id = auth.uid() for no key update;
  if current_state = 'new' then
    update public.chats set state = 'ended' where id = p_chat
      returning updated_at into changed;
    return jsonb_build_object('cancelled_at', changed);
  elsif current_state in ('running', 'asking', 'idle', 'finished', 'your_turn', 'limited') then
    insert into public.chat_in (chat_id, kind, key, data)
      values (p_chat, 'stop', p_key, 'startup');
    return jsonb_build_object('queued', true);
  end if;
  return jsonb_build_object('queued', false);
end;
$$;

-- Only workers offering ready programs can accept a handoff in the claim
-- response. Older workers keep the five-argument function and separate begin.
create function public.chat_inbox_take(
  p_worker uuid, p_run uuid, p_live uuid[], p_terminals uuid[], p_finished_keys bigint[],
  p_controls uuid[]
) returns jsonb language plpgsql set search_path = '' as $$
declare
  page jsonb;
  command jsonb;
  position integer := 0;
begin
  page := public.chat_inbox_take(p_worker, p_run, p_live, p_terminals, p_finished_keys);
  for command in select value from jsonb_array_elements(page->'commands') loop
    -- A targeted startup Stop still needs the worker's start-key check.
    if command->>'kind' in ('interrupt', 'stop') and command->>'data' is null
        and (command->>'chat_id')::uuid = any(p_controls)
        and (command->>'chat_id')::uuid = any(p_live)
        and not (command->>'delivery_started')::boolean then
      if not public.chat_inbox_begin(p_worker, p_run, (command->>'id')::bigint) then
        raise exception 'The chat command claim changed' using errcode = '55000';
      end if;
      page := jsonb_set(page, array['commands', position::text, 'control_started'], 'true');
    end if;
    position := position + 1;
  end loop;
  return page;
end;
$$;

revoke all on function public.stop_chat_opening(uuid, text),
  public.chat_inbox_take(uuid, uuid, uuid[], uuid[], bigint[], uuid[]) from public, anon;
grant execute on function public.stop_chat_opening(uuid, text),
  public.chat_inbox_take(uuid, uuid, uuid[], uuid[], bigint[], uuid[]) to authenticated;
