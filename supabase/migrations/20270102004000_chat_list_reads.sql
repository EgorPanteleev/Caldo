-- Count each chat from this device's own read point, in one request. A
-- chat first seen on this device uses time until it has a read sequence.
create function public.chat_unread_counts(p_anchors jsonb)
returns table (chat_id uuid, unread bigint)
language sql stable security invoker set search_path = ''
as $$
  select chat.id,
    case when a.after_seq is not null then
      (select count(*) from public.chat_items i
       where i.chat_id = chat.id and i.kind in ('text', 'ask')
         and i.seq > a.after_seq)
    else
      (select count(*) from public.chat_items i
       where i.chat_id = chat.id and i.kind in ('text', 'ask')
         and i.at > a.after_at)
    end
  from jsonb_to_recordset(
    case when jsonb_typeof(p_anchors) = 'array' then
      case when jsonb_array_length(p_anchors) <= 100 then p_anchors else '[]' end
    else '[]' end
  ) as a(chat_id uuid, after_seq integer, after_at timestamptz)
  join public.chats chat on chat.id = a.chat_id
  where a.after_seq is not null or a.after_at is not null;
$$;

revoke all on function public.chat_unread_counts(jsonb) from public, anon;
grant execute on function public.chat_unread_counts(jsonb) to authenticated;

create index chat_items_unread_at on public.chat_items (chat_id, at)
  where kind in ('text', 'ask');

-- An activity timestamp can be shared by more than one chat. Include the
-- tie breaker so walking history does not depend on heap order or offsets.
drop index public.chats_by_user;
create index chats_by_user on public.chats (user_id, updated_at desc, id);
create index chats_history_by_project
  on public.chats (user_id, project_id, updated_at desc, id)
  where project_id is not null;
