-- Order a delayed queue read, a Realtime update and the editor's response
-- without changing a message's timestamp, delivery order or attachments.
alter table public.chat_in add column edit_version integer not null default 0;

create function public.edit_queued_message(
  p_chat uuid, p_key text, p_before text, p_version integer, p_text text
) returns jsonb language plpgsql set search_path = '' as $$
declare
  line_id bigint;
  version integer;
  excerpt text;
begin
  if p_text is null or p_text !~ '[^[:space:]]' or p_key like 'limit%' then
    return null;
  end if;
  -- The worker claims a new chat by updating this same row. Either it
  -- reads the replacement or the edit loses and the original is untouched.
  perform 1 from public.chats
    where id = p_chat and user_id = auth.uid() and mode = 'chat'
      and state in ('waiting', 'new')
    for update;
  if not found then return null; end if;

  update public.chat_in
    set data = p_text, edit_version = edit_version + 1
    where chat_id = p_chat and user_id = auth.uid() and kind = 'line'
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

revoke all on function public.edit_queued_message(uuid, text, text, integer, text)
  from public, anon;
grant execute on function public.edit_queued_message(uuid, text, text, integer, text)
  to authenticated;
