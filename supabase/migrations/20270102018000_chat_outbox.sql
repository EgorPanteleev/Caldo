-- A worker removes the inbox row on delivery. Keep just the key, even
-- after delivery or withdrawal, so a lost HTTP reply is safe to retry.
create table public.chat_line_receipts (
  chat_id uuid not null references public.chats(id) on delete cascade,
  key text not null,
  primary key (chat_id, key)
);
alter table public.chat_line_receipts enable row level security;
revoke all on public.chat_line_receipts from public, anon, authenticated;

create function public.send_chat_line(
  p_chat uuid, p_key text, p_text text, p_files jsonb
) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.chats
      where id = p_chat and user_id = auth.uid() and mode = 'chat'
        and agent in ('claude', 'codex')) then
    raise exception 'Chat unavailable' using errcode = '22023';
  end if;
  insert into public.chat_line_receipts (chat_id, key) values (p_chat, p_key)
    on conflict do nothing;
  if not found then return false; end if;
  insert into public.chat_in (chat_id, user_id, kind, key, data, files)
    values (p_chat, auth.uid(), 'line', p_key, p_text, p_files);
  return true;
end;
$$;

revoke all on function public.send_chat_line(uuid, text, text, jsonb) from public, anon;
grant execute on function public.send_chat_line(uuid, text, text, jsonb) to authenticated;
