-- A provider identity may outlive every worker. Keep the existing login ID
-- as the chat FK and the private folder name on its worker.
create schema caldo_accounts;
revoke all on schema caldo_accounts from public, anon, authenticated;

create table public.agent_identities (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  agent text not null check (agent in ('claude', 'codex')),
  name text not null default '',
  email text,
  plan text,
  created_at timestamptz not null default now(),
  unique (id, user_id, agent)
);
create index agent_identities_by_user on public.agent_identities (user_id, created_at);
alter table public.agent_identities enable row level security;
revoke all on public.agent_identities from public, anon, authenticated;
grant select, insert (agent, name), update (name) on public.agent_identities to authenticated;
create policy "own provider identities" on public.agent_identities to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- One independent identity per old login, even if two emails look alike.
-- Leave any unverified details on the worker login until it reports ready.
alter table public.agent_accounts add column identity_id uuid;
insert into public.agent_identities (id, user_id, agent, name, email, plan, created_at)
  select id, user_id, agent, name,
    case when state = 'ready' then email end,
    case when state = 'ready' then plan end, created_at
  from public.agent_accounts;
update public.agent_accounts set identity_id = id;
alter table public.agent_accounts
  alter column identity_id set not null,
  add foreign key (identity_id, user_id, agent)
    references public.agent_identities (id, user_id, agent),
  add unique (identity_id, worker_id);
create index agent_accounts_worker on public.agent_accounts (worker_id);
create index chats_by_login on public.chats (account) where account is not null;
alter publication supabase_realtime add table public.agent_identities;

-- Keep the legacy sign-in and probe fields writable. Only the RPCs may
-- associate a login with an existing identity.
revoke all on public.agent_accounts from public, anon, authenticated;
grant select, delete,
  insert (id, user_id, worker_id, agent, main, name, email, plan, state, note,
          login_url, login_hint, login_code, usage, usage_at, created_at),
  update (name, email, plan, state, note, login_url, login_hint, login_code,
          usage, usage_at)
  on public.agent_accounts to authenticated;

create function caldo_accounts.email(value text)
returns text language sql immutable set search_path = '' as $$
  select nullif(lower(btrim(value, E' \t\n\r\f\013')), '')
$$;

-- Legacy inserts have no identity. A worker's main CLI can change outside
-- the app, so move that binding away before applying a logout or switch.
create function caldo_accounts.bind_login()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  provider public.agent_identities;
  reported text := caldo_accounts.email(new.email);
begin
  if new.identity_id is not null then
    select * into strict provider from public.agent_identities
      where id = new.identity_id and user_id = new.user_id and agent = new.agent
      for no key update;
    if new.main and tg_op = 'UPDATE' and old.identity_id = new.identity_id and
       ((new.state = 'signed_out' and old.state <> 'signed_out') or
        (new.state = 'ready' and caldo_accounts.email(provider.email) is not null
         and reported is distinct from caldo_accounts.email(provider.email))) then
      new.identity_id := null;
      new.name := '';
      new.usage := null;
      new.usage_at := null;
      if new.state = 'signed_out' then
        new.email := null;
        new.plan := null;
      end if;
    end if;
  end if;

  if new.identity_id is null then
    insert into public.agent_identities (user_id, agent, name, email, plan)
    values (new.user_id, new.agent, new.name,
      case when new.state = 'ready' then new.email end,
      case when new.state = 'ready' then new.plan end)
    returning id into new.identity_id;
    return new;
  end if;

  if tg_op = 'INSERT' or new.identity_id <> old.identity_id then
    new.name := provider.name;
  end if;
  if new.state = 'ready' then
    if caldo_accounts.email(provider.email) is not null and
       reported is distinct from caldo_accounts.email(provider.email) then
      raise exception 'Sign in with the assigned provider account' using errcode = '23514';
    end if;
    if reported is not null and
       (provider.email, provider.plan) is distinct from (new.email, new.plan) then
      update public.agent_identities set email = new.email, plan = new.plan
        where id = new.identity_id;
    end if;
  end if;
  return new;
end $$;

create trigger bind_login before insert or update of identity_id, state, email, plan
  on public.agent_accounts for each row execute function caldo_accounts.bind_login();

-- Both the new identity editor and old login editor rename the same card.
-- Only change rows still showing a different label.
create function caldo_accounts.rename()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'agent_accounts' then
    update public.agent_identities set name = new.name
      where id = new.identity_id and name <> new.name;
  else
    update public.agent_accounts set name = new.name
      where identity_id = new.id and name <> new.name;
  end if;
  return null;
end $$;
create trigger rename_login after update of name on public.agent_accounts
  for each row when (old.name <> new.name) execute function caldo_accounts.rename();
create trigger rename_identity after update of name on public.agent_identities
  for each row when (old.name <> new.name) execute function caldo_accounts.rename();

-- A login ID from another owner, worker or provider is never a valid
-- selection. Keep the old nullable FK for worker/account deletion cascades.
create function caldo_accounts.check_chat_login()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.account is not null and not exists (
    select 1 from public.agent_accounts a where a.id = new.account
      and a.user_id = new.user_id and a.worker_id = new.worker_id and a.agent = new.agent
      for key share
  ) then
    if tg_op = 'UPDATE' and new.worker_id is null and old.worker_id is not null
       and not exists (select 1 from public.workers where id = old.worker_id) then
      new.account := null;
    else
      raise exception 'Invalid chat login' using errcode = '23503';
    end if;
  end if;
  return new;
end $$;
create trigger check_chat_login before insert or update of account, user_id, worker_id, agent
  on public.chats for each row execute function caldo_accounts.check_chat_login();

create function caldo_accounts.prevent_fallback()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if exists (select 1 from public.workers where id = old.worker_id)
     and exists (select 1 from auth.users where id = old.user_id)
     and exists (select 1 from public.chats where account = old.id) then
    raise exception 'Login is in use by a chat' using errcode = '23503';
  end if;
  return old;
end $$;
create trigger prevent_login_fallback before delete on public.agent_accounts
  for each row execute function caldo_accounts.prevent_fallback();

-- Public keys are registered by the signed-in account. Secret keys never
-- leave the workers. Changing a registered key retires its outstanding grants.
create table public.agent_worker_keys (
  worker_id uuid primary key references public.workers on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  public_key text not null check (length(public_key) = 44 and
    public_key ~ '^[A-Za-z0-9+/]{43}=$' and
    public_key = encode(decode(public_key, 'base64'), 'base64') and
    public_key <> repeat('A',43) || '=')
);
alter table public.agent_worker_keys enable row level security;
revoke all on public.agent_worker_keys from public, anon, authenticated;
grant select, insert, update, delete on public.agent_worker_keys to authenticated;
create policy "own worker keys" on public.agent_worker_keys to authenticated
  using (user_id = (select auth.uid()))
  with check (user_id = (select auth.uid()) and exists (
    select 1 from public.workers w where w.id = worker_id and w.user_id = (select auth.uid())
  ));

create table public.agent_account_transfers (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users on delete cascade,
  identity_id uuid not null references public.agent_identities on delete cascade,
  source_id uuid not null references public.agent_accounts on delete cascade,
  target_id uuid not null unique references public.agent_accounts on delete cascade,
  source_key text not null,
  target_key text not null,
  expires_at timestamptz not null default (clock_timestamp() + interval '5 minutes'),
  envelope text,
  delivered boolean generated always as (envelope is not null) stored,
  check (source_id <> target_id and source_key <> target_key)
);
create index agent_transfers_source on public.agent_account_transfers (source_id);
create index agent_transfers_expiry on public.agent_account_transfers (user_id, expires_at);
alter table public.agent_account_transfers enable row level security;
revoke all on public.agent_account_transfers from public, anon, authenticated;
-- Discovery must never return the ciphertext. Only take can release it.
grant select (id, user_id, identity_id, source_id, target_id, source_key,
              target_key, expires_at, delivered)
  on public.agent_account_transfers to authenticated;
create policy "own pending transfers" on public.agent_account_transfers for select to authenticated
  using (user_id = (select auth.uid()) and expires_at > now());

create function caldo_accounts.revoke_transfers()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_table_name = 'agent_worker_keys' then
    delete from public.agent_account_transfers t using public.agent_accounts a
      where a.worker_id = old.worker_id and (a.id = t.source_id or a.id = t.target_id);
  else
    delete from public.agent_account_transfers
      where source_id = old.id or target_id = old.id;
  end if;
  return null;
end $$;
create trigger rotate_worker_key after update on public.agent_worker_keys
  for each row when (old.* is distinct from new.*) execute function caldo_accounts.revoke_transfers();
create trigger remove_worker_key after delete on public.agent_worker_keys
  for each row execute function caldo_accounts.revoke_transfers();
create trigger revoke_login_transfers after update on public.agent_accounts
  for each row when (old.state <> new.state or old.identity_id <> new.identity_id
                     or old.email is distinct from new.email)
  execute function caldo_accounts.revoke_transfers();

-- Lock the endpoints before the transfer, in the same order as revocation.
-- A grant cannot survive a change of login, capability, owner or pinned key.
create function caldo_accounts.valid_transfer(p_transfer uuid)
returns boolean language sql set search_path = '' as $$
  select exists (
    select 1 from public.agent_account_transfers t
    join public.agent_accounts s on s.id = t.source_id and s.user_id = t.user_id
      and s.identity_id = t.identity_id and s.state = 'ready' and s.agent = 'codex'
    join public.agent_accounts d on d.id = t.target_id and d.user_id = t.user_id
      and d.identity_id = t.identity_id and d.state = 'signed_out' and not d.main
    join public.agent_identities i on i.id = t.identity_id
      and caldo_accounts.email(i.email) = caldo_accounts.email(s.email)
    join public.workers sw on sw.id = s.worker_id and sw.user_id = t.user_id
    join public.workers dw on dw.id = d.worker_id and dw.user_id = t.user_id
    join public.agent_worker_keys sk on sk.worker_id = sw.id
      and sk.user_id = t.user_id and sk.public_key = t.source_key
    join public.agent_worker_keys dk on dk.worker_id = dw.id
      and dk.user_id = t.user_id and dk.public_key = t.target_key
    where t.id = p_transfer and t.user_id = auth.uid() and t.expires_at > clock_timestamp()
      and sw.agents @> '[{"id":"codex","accounts":true,"account_transfer":true}]'
      and dw.agents @> '[{"id":"codex","accounts":true,"account_transfer":true}]'
    for share of s, d, sw, dw, sk, dk
  )
$$;

create function public.set_agent_account_worker(
  p_identity uuid, p_worker uuid, p_enabled boolean, p_source uuid default null
) returns uuid language plpgsql security definer set search_path = '' as $$
declare
  owner_id uuid := auth.uid();
  provider public.agent_identities;
  available jsonb;
  login_id uuid;
  transfer_id uuid;
begin
  if p_enabled is null or (not p_enabled and p_source is not null) then
    raise exception 'Invalid assignment' using errcode = '22023';
  end if;
  select agents into available from public.workers
    where id = p_worker and user_id = owner_id for share;
  select * into provider from public.agent_identities
    where id = p_identity and user_id = owner_id for no key update;
  if not found or available is null then
    raise exception 'Unknown account or worker' using errcode = '42501';
  end if;
  if not p_enabled then
    delete from public.agent_accounts where identity_id = p_identity
      and worker_id = p_worker and user_id = owner_id and not main;
    if not found then
      raise exception 'No extra login assigned to this worker' using errcode = '22023';
    end if;
    return null;
  end if;

  if not (available @> jsonb_build_array(jsonb_build_object(
      'id', provider.agent, 'accounts', true))) or
     (caldo_accounts.email(provider.email) is null and exists (
       select 1 from public.agent_accounts where identity_id = p_identity
     )) then
    raise exception 'Incompatible worker or unverified account' using errcode = '22023';
  end if;
  insert into public.agent_accounts (user_id, worker_id, agent, identity_id, state)
    values (owner_id, p_worker, provider.agent, p_identity,
      case when p_source is null then 'new' else 'signed_out' end)
    returning id into login_id;
  if p_source is not null then
    delete from public.agent_account_transfers
      where user_id = owner_id and expires_at <= clock_timestamp();
    insert into public.agent_account_transfers
      (user_id, identity_id, source_id, target_id, source_key, target_key)
    select owner_id, p_identity, p_source, login_id, sk.public_key, dk.public_key
      from public.agent_accounts s
      join public.agent_worker_keys sk on sk.worker_id = s.worker_id and sk.user_id = owner_id
      join public.agent_worker_keys dk on dk.worker_id = p_worker and dk.user_id = owner_id
      where s.id = p_source and s.user_id = owner_id and s.identity_id = p_identity
        and s.worker_id <> p_worker and sk.public_key <> dk.public_key
      returning id into transfer_id;
    if transfer_id is null or not caldo_accounts.valid_transfer(transfer_id) then
      raise exception 'Account transfer unavailable' using errcode = '22023';
    end if;
  end if;
  return login_id;
end $$;

-- Existing sign-ins are linked only on explicit request. Preserve the
-- worker's folder, login ID, usage, and every chat already using it.
create function public.link_agent_account(p_identity uuid, p_account uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare
  login public.agent_accounts;
  provider public.agent_identities;
begin
  select * into login from public.agent_accounts
    where id = p_account and user_id = auth.uid() for update;
  select * into provider from public.agent_identities
    where id = p_identity and user_id = auth.uid() for no key update;
  if login.id is null or provider.id is null then
    raise exception 'Unknown account or login' using errcode = '42501';
  end if;
  if login.agent <> provider.agent or login.state <> 'ready'
     or caldo_accounts.email(login.email) is null
     or caldo_accounts.email(login.email) is distinct from caldo_accounts.email(provider.email) then
    raise exception 'Incompatible login' using errcode = '22023';
  end if;
  update public.agent_accounts set identity_id = p_identity where id = p_account;
  return p_account;
end $$;

-- Opaque ciphertext only. The workers authenticate all grant metadata as
-- associated data and verify the provider identity before reporting ready.
create function public.deliver_agent_account_transfer(p_transfer uuid, p_envelope text)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if p_envelope is null or octet_length(p_envelope) not between 40 and 96000
     or p_envelope !~ '^[A-Za-z0-9+/]+={0,2}$' or length(p_envelope) % 4 <> 0 then
    return false;
  end if;
  -- Require canonical base64 and at least one byte beyond nonce and tag.
  if (length(p_envelope) = 40 and right(p_envelope, 2) = '==') or
     replace(encode(decode(p_envelope, 'base64'), 'base64'), E'\n', '') <> p_envelope then
    return false;
  end if;
  if not caldo_accounts.valid_transfer(p_transfer) then return false; end if;
  update public.agent_account_transfers set envelope = p_envelope
    where id = p_transfer and user_id = auth.uid() and envelope is null
      and expires_at > clock_timestamp();
  return found;
end $$;

create function public.take_agent_account_transfer(p_transfer uuid)
returns text language plpgsql security definer set search_path = '' as $$
declare
  result text;
begin
  if not caldo_accounts.valid_transfer(p_transfer) then return null; end if;
  delete from public.agent_account_transfers
    where id = p_transfer and user_id = auth.uid() and envelope is not null
      and expires_at > clock_timestamp()
    returning envelope into result;
  return result;
end $$;

revoke all on all functions in schema caldo_accounts from public, anon, authenticated;
revoke all on function public.set_agent_account_worker(uuid, uuid, boolean, uuid),
  public.link_agent_account(uuid, uuid),
  public.deliver_agent_account_transfer(uuid, text),
  public.take_agent_account_transfer(uuid)
  from public, anon, authenticated;
grant execute on function public.set_agent_account_worker(uuid, uuid, boolean, uuid),
  public.link_agent_account(uuid, uuid),
  public.deliver_agent_account_transfer(uuid, text),
  public.take_agent_account_transfer(uuid)
  to authenticated;
