-- The live worker already publishes the reply's ID and sequence with its
-- streaming deltas. Store that same item through the scoped writer.
create function public.scoped_worker_save_reply(
  p_token text, p_chat uuid, p_item text, p_seq integer, p_text text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  worker record;
  existing record;
  item_body jsonb;
begin
  select * into worker from caldo_worker_access.identify(p_token);
  perform 1 from public.chats c
    where c.id = p_chat and c.worker_id = worker.worker_id
      and c.user_id = worker.user_id and c.mode = 'chat'
    for no key update;
  if not found then
    raise exception 'Chat is not assigned to this worker' using errcode = '42501';
  end if;
  if p_item is null or octet_length(p_item) not between 1 and 512
      or starts_with(p_item, 'scoped:') or starts_with(p_item, 'u')
      or p_seq is null or p_seq < 0
      or p_text is null or octet_length(p_text) > 262144 then
    raise exception 'Invalid transcript reply' using errcode = '22023';
  end if;
  item_body := jsonb_build_object('text', p_text);
  select i.seq, i.user_id, i.kind, i.body into existing
    from public.chat_items i where i.chat_id = p_chat and i.id = p_item;
  if found then
    if (existing.user_id, existing.kind, existing.body)
      is distinct from (worker.user_id, 'text', item_body) then
      raise exception 'This reply ID was already used' using errcode = '23505';
    end if;
    return existing.seq;
  end if;

  insert into public.chat_items (chat_id, id, seq, user_id, kind, body)
    values (p_chat, p_item, p_seq, worker.user_id, 'text', item_body);
  return p_seq;
end
$$;

-- Provisioning this generation also proves that the matching runtime RPC
-- was deployed. An older server must not rotate a working credential.
create function public.issue_worker_runtime_credential(p_worker uuid)
returns text language sql set search_path = ''
as $$
  select public.issue_worker_credential(p_worker);
$$;

revoke all on function public.scoped_worker_save_reply(text, uuid, text, integer, text),
  public.issue_worker_runtime_credential(uuid) from public, anon, authenticated;
grant execute on function public.scoped_worker_save_reply(text, uuid, text, integer, text)
  to anon;
grant execute on function public.issue_worker_runtime_credential(uuid) to authenticated;
