-- The list recounts unread items when the chat's activity changes. A turn
-- can finish before its last reply is saved, so that reply must also
-- advance the activity time in the same transaction that makes it count.
create function public.chat_items_touch_chats()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.chats
    set updated_at = clock_timestamp()
    where id in (
      select chat_id from new_items where kind in ('text', 'ask')
    );
  return null;
end;
$$;

create trigger chat_items_touch_chats
  after insert on public.chat_items
  referencing new table as new_items
  for each statement execute function public.chat_items_touch_chats();
