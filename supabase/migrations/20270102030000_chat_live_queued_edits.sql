create function public.edit_live_queued_message(
  p_chat uuid, p_id bigint, p_key text, p_before text, p_version integer, p_text text
) returns jsonb language plpgsql set search_path = '' as $$
declare
  line_id bigint;
  version integer;
  excerpt text;
begin
  if p_text is null or p_text !~ '[^[:space:]]' or p_key like 'limit%' then
    return null;
  end if;
  -- Keep the held-chat RPC's Start boundary. Here the worker can take
  -- a line independently, so the write must still check its claim.
  perform 1 from public.chats
    where id = p_chat and user_id = auth.uid() and mode = 'chat'
      and state not in ('waiting', 'new')
    for no key update;
  if not found then return null; end if;

  update public.chat_in
    set data = p_text, edit_version = edit_version + 1
    where id = p_id and chat_id = p_chat and user_id = auth.uid() and kind = 'line'
      and key = p_key and sender is null and data = p_before
      and edit_version = p_version and delivery_owner is null
      and not delivery_started and delivery_issue is null
    returning id, edit_version into line_id, version;
  if not found then return null; end if;

  -- Mirror chat_in_keep_first_message without reporting worker activity.
  update public.chats c
    set first_message_excerpt = left(
      btrim(regexp_replace(p_text, '[[:space:]]+', ' ', 'g')), 240
    )
    where c.id = p_chat and c.first_message_seq is null
      and c.title !~ '[^[:space:]]' and c.prompt !~ '[^[:space:]]'
      and line_id = (
        select i.id from public.chat_in i
        where i.chat_id = p_chat and i.kind = 'line' and i.data ~ '[^[:space:]]'
          and i.sender->>'event' is null and coalesce(i.key, '') not like 'limit%'
          and i.delivery_issue is null
        order by i.delivery_order limit 1
      )
    returning c.first_message_excerpt into excerpt;
  return jsonb_build_object('edit_version', version, 'excerpt', excerpt);
end;
$$;

revoke all on function public.edit_live_queued_message(uuid, bigint, text, text, integer, text)
  from public, anon;
grant execute on function public.edit_live_queued_message(uuid, bigint, text, text, integer, text)
  to authenticated;
