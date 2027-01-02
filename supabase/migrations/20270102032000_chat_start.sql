-- Start and the last upload can arrive in either order. Only original online
-- sends can complete a request. A later outbox replay has no launch authority.
alter table public.chat_line_receipts add column live_send boolean not null default false;

create table public.chat_start_requests (
  chat_id uuid primary key references public.chats(id) on delete cascade,
  keys text[] not null,
  expires_at timestamptz not null
);
alter table public.chat_start_requests enable row level security;
revoke all on public.chat_start_requests from public, anon, authenticated;

-- Called under the chat-in advisory lock and the owner's chat row lock.
create function public.release_chat_start(p_chat uuid)
returns void language plpgsql set search_path = '' as $$
begin
  update public.chats c set state = 'new'
    from public.chat_start_requests s
    where c.id = p_chat and c.user_id = auth.uid() and c.state = 'waiting'
      and s.chat_id = c.id and s.expires_at > clock_timestamp()
      and not exists (
        select from unnest(s.keys) k
        where not exists (
          select from public.chat_line_receipts r
          join public.chat_in i on i.chat_id = r.chat_id and i.key = r.key
          where r.chat_id = c.id and r.key = k and r.live_send
            and i.user_id = c.user_id and i.kind = 'line' and i.sender is null
            and i.delivery_issue is null and i.delivery_owner is null
            and not i.delivery_started
        )
      );
end;
$$;
revoke all on function public.release_chat_start(uuid) from public, anon, authenticated;

create function public.clear_chat_start()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'chats' then
    delete from public.chat_start_requests where chat_id = old.id;
  else
    delete from public.chat_start_requests where chat_id = new.chat_id;
  end if;
  return null;
end;
$$;
revoke all on function public.clear_chat_start() from public, anon, authenticated;
create trigger chat_start_retire after update of state, worker_id, mode, agent on public.chats
  for each row when (old.state = 'waiting' and
    (new.state, new.worker_id, new.mode, new.agent) is distinct from
    (old.state, old.worker_id, old.mode, old.agent))
  execute function public.clear_chat_start();
create trigger chat_start_stop after insert on public.chat_in
  for each row when (new.kind = 'stop') execute function public.clear_chat_start();

create function public.start_chat_after_lines(p_chat uuid, p_keys text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if coalesce(cardinality(p_keys), 0) = 0 or array_position(p_keys, null) is not null then
    raise exception 'Missing message keys' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || p_chat::text, 0));
  perform 1 from public.chats
    where id = p_chat and user_id = auth.uid() and state = 'waiting'
      and mode = 'chat' and agent in ('claude', 'codex') for no key update;
  if found and not exists (
    select from public.chat_in where chat_id = p_chat and kind = 'stop'
      and data = 'startup' and delivery_issue is null
  ) then
    insert into public.chat_start_requests (chat_id, keys, expires_at)
      values (p_chat, p_keys, clock_timestamp() + interval '5 minutes')
      on conflict (chat_id) do update set keys = excluded.keys, expires_at = excluded.expires_at;
    perform public.release_chat_start(p_chat);
  end if;
  return (select jsonb_build_object('state', state, 'updated_at', updated_at)
    from public.chats where id = p_chat and user_id = auth.uid());
end;
$$;

-- Use the same receipt and inbox ordering as send_chat_line. With a single
-- unsent line, Start can travel in this call and commit with the message.
create function public.send_chat_line_now(
  p_chat uuid, p_key text, p_text text, p_files jsonb, p_start boolean
) returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  accepted boolean;
begin
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || p_chat::text, 0));
  perform 1 from public.chats where id = p_chat and user_id = auth.uid()
    and mode = 'chat' and agent in ('claude', 'codex') for no key update;
  if not found then raise exception 'Chat unavailable' using errcode = '22023'; end if;
  accepted := public.send_chat_line(p_chat, p_key, p_text, p_files);
  if accepted then
    update public.chat_line_receipts set live_send = true where chat_id = p_chat and key = p_key;
    if p_start then
      perform public.start_chat_after_lines(p_chat, array[p_key]);
    elsif exists (select from public.chat_start_requests
                   where chat_id = p_chat and p_key = any(keys)) then
      perform public.release_chat_start(p_chat);
    end if;
  end if;
  return (select jsonb_build_object('accepted', accepted, 'state', state, 'updated_at', updated_at)
    from public.chats where id = p_chat);
end;
$$;

revoke all on function public.start_chat_after_lines(uuid, text[]),
  public.send_chat_line_now(uuid, text, text, jsonb, boolean) from public, anon;
grant execute on function public.start_chat_after_lines(uuid, text[]),
  public.send_chat_line_now(uuid, text, text, jsonb, boolean) to authenticated;

-- Take the same lock before the unique receipt, including when a legacy
-- client or replay races the original request for the same key.
create or replace function public.send_chat_line(
  p_chat uuid, p_key text, p_text text, p_files jsonb
) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not exists (select 1 from public.chats
      where id = p_chat and user_id = auth.uid() and mode = 'chat'
        and agent in ('claude', 'codex')) then
    raise exception 'Chat unavailable' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || p_chat::text, 0));
  insert into public.chat_line_receipts (chat_id, key) values (p_chat, p_key)
    on conflict do nothing;
  if not found then return false; end if;
  insert into public.chat_in (chat_id, user_id, kind, key, data, files)
    values (p_chat, auth.uid(), 'line', p_key, p_text, p_files);
  return true;
end;
$$;

-- Stop can also arrive from a different device while uploads are pending.
create or replace function public.stop_chat_opening(p_chat uuid, p_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  current_state text;
  changed timestamptz;
begin
  -- Match the lock order of an incoming line and its title update.
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || p_chat::text, 0));
  -- A concurrent send may already hold a key-share lock for its receipt.
  select state into current_state from public.chats
    where id = p_chat and user_id = auth.uid() for no key update;
  if current_state = 'waiting' then
    delete from public.chat_start_requests where chat_id = p_chat;
  elsif current_state = 'new' then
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
