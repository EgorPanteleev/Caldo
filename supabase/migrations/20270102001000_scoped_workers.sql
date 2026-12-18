-- Scoped workers use the public API role plus an opaque per-worker credential.
-- The account's existing RLS and RPCs still serve app and legacy worker sessions.
create schema caldo_worker_access;
revoke all on schema caldo_worker_access from public, anon, authenticated;

create table caldo_worker_access.credentials (
  worker_id uuid primary key references public.workers (id) on delete cascade,
  user_id uuid not null references auth.users (id) on delete cascade,
  token_hash bytea not null unique
);
alter table caldo_worker_access.credentials enable row level security;
revoke all on caldo_worker_access.credentials from public, anon, authenticated;

-- Only an account owner can issue a credential for its own registered worker.
-- Issuing another rotates the credential. The server stores only its hash.
create function public.issue_worker_credential(p_worker uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  account_id uuid := auth.uid();
  token text;
begin
  perform 1 from public.workers w
    where w.id = p_worker and w.user_id = account_id
    for no key update;
  if not found then
    raise exception 'Worker is not owned by this account' using errcode = '42501';
  end if;

  token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into caldo_worker_access.credentials (worker_id, user_id, token_hash)
    values (p_worker, account_id, sha256(convert_to(token, 'UTF8')))
    on conflict (worker_id) do update
      set user_id = excluded.user_id, token_hash = excluded.token_hash;
  return token;
end
$$;

create function public.revoke_worker_credential(p_worker uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  account_id uuid := auth.uid();
begin
  perform 1 from public.workers w
    where w.id = p_worker and w.user_id = account_id
    for no key update;
  if not found then
    raise exception 'Worker is not owned by this account' using errcode = '42501';
  end if;

  delete from caldo_worker_access.credentials a where a.worker_id = p_worker;
  return found;
end
$$;

-- Lock the same worker row as issue/revoke. Then check the hash again in case
-- a rotation won the lock. A request can finish before revocation, never
-- acquire the worker after revocation with a credential that was retired.
create function caldo_worker_access.identify(p_token text)
returns table (worker_id uuid, user_id uuid)
language plpgsql
set search_path = ''
as $$
declare
  presented_hash bytea;
begin
  if octet_length(p_token) = 64 and p_token ~ '^[0-9a-f]{64}$' then
    presented_hash := sha256(convert_to(p_token, 'UTF8'));
    select w.id, w.user_id into worker_id, user_id
      from caldo_worker_access.credentials a
      join public.workers w on w.id = a.worker_id and w.user_id = a.user_id
      where a.token_hash = presented_hash
      for no key update of w;
    if found then
      perform 1 from caldo_worker_access.credentials a
        where a.worker_id = identify.worker_id and a.token_hash = presented_hash
        for key share;
      if found then
        return next;
        return;
      end if;
    end if;
  end if;
  raise exception 'Invalid worker credential' using errcode = '28000';
end
$$;

create function public.scoped_worker_heartbeat(p_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  worker record;
begin
  select * into worker from caldo_worker_access.identify(p_token);
  update public.workers w set seen_at = clock_timestamp()
    where w.id = worker.worker_id;
  return worker.worker_id;
end
$$;

create function public.scoped_worker_chat(p_token text, p_chat uuid)
returns table (id uuid, mode text, state text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  worker record;
begin
  select * into worker from caldo_worker_access.identify(p_token);
  return query select c.id, c.mode, c.state from public.chats c
    where c.id = p_chat and c.worker_id = worker.worker_id and c.user_id = worker.user_id;
  if not found then
    raise exception 'Chat is not assigned to this worker' using errcode = '42501';
  end if;
end
$$;

-- A finalized reply is a normal transcript item. Its own ID namespace keeps
-- it away from user input and the legacy writer's item IDs.
create function public.scoped_worker_post_text(p_token text, p_chat uuid, p_item uuid, p_text text)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  worker record;
  item_id text := 'scoped:' || p_item::text;
  item_body jsonb;
  existing record;
  next_seq integer;
begin
  select * into worker from caldo_worker_access.identify(p_token);
  -- Keep assignment and sequence allocation stable until the reply is saved.
  perform 1 from public.chats c
    where c.id = p_chat and c.worker_id = worker.worker_id
      and c.user_id = worker.user_id and c.mode = 'chat'
    for no key update;
  if not found then
    raise exception 'Chat is not assigned to this worker' using errcode = '42501';
  end if;
  if p_item is null or p_text is null or octet_length(p_text) not between 1 and 262144 then
    raise exception 'A reply needs an ID and between 1 and 262144 bytes' using errcode = '22023';
  end if;
  item_body := jsonb_build_object('text', p_text);

  select i.seq, i.user_id, i.kind, i.body into existing
    from public.chat_items i where i.chat_id = p_chat and i.id = item_id;
  if found then
    if (existing.user_id, existing.kind, existing.body)
      is distinct from (worker.user_id, 'text', item_body) then
      raise exception 'This reply ID was already used' using errcode = '23505';
    end if;
    return existing.seq;
  end if;

  select coalesce(max(i.seq), 0) + 1 into next_seq
    from public.chat_items i where i.chat_id = p_chat;
  insert into public.chat_items (chat_id, id, seq, user_id, kind, body)
    values (p_chat, item_id, next_seq, worker.user_id, 'text', item_body);
  return next_seq;
end
$$;

revoke all on function caldo_worker_access.identify(text) from public, anon, authenticated;
revoke all on function public.issue_worker_credential(uuid),
  public.revoke_worker_credential(uuid), public.scoped_worker_heartbeat(text),
  public.scoped_worker_chat(text, uuid), public.scoped_worker_post_text(text, uuid, uuid, text)
  from public, anon, authenticated;
grant execute on function public.issue_worker_credential(uuid),
  public.revoke_worker_credential(uuid) to authenticated;
grant execute on function public.scoped_worker_heartbeat(text),
  public.scoped_worker_chat(text, uuid), public.scoped_worker_post_text(text, uuid, uuid, text)
  to anon;
