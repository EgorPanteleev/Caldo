-- Roles (asked 2026-12-01: "add the forth entity, that contains all of
-- this 3 … precisely role i will attach on the chats, other 3 entities will
-- be under the hood"): a name over rules (`agent_rules`), permission sets
-- (`agent_allow_sets`) and subscriptions kept for reuse
-- (`agent_subscriptions`). A chat is given roles (`chats.roles`), not the
-- three themselves.
--
-- Read live, as permission sets are: the worker reads a chat's roles'
-- rules and sets afresh at each start of its program, so a role changed
-- reaches every chat that has it the next time it starts. Subscriptions
-- need a row per chat for what it has seen, so a role's are written into
-- `chat_subscriptions` here, by trigger, as roles are given, changed or
-- taken (`from_role`); the worker watches them as any other.

-- A subscription kept for roles: what `chat_subscriptions` holds, less a
-- chat and what it has seen. No target, the repository of the folder of
-- each chat it is given to.
create table public.agent_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 100),
  source text not null default 'github_pulls' check (source in ('github_pulls')),
  target text check (target ~ '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'),
  events text[] not null default '{opened}'
    check (events <@ array['opened', 'pushed', 'closed']::text[]
           and cardinality(events) > 0),
  note text,
  created_at timestamptz not null default now()
);

create index agent_subscriptions_by_user on public.agent_subscriptions (user_id, name);

alter table public.agent_subscriptions enable row level security;

create policy "own subscriptions" on public.agent_subscriptions for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

grant select, insert, update, delete on public.agent_subscriptions to authenticated;

-- Ids, not copies: an id whose row is gone is passed over.
create table public.agent_roles (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 100),
  rules uuid[] not null default '{}',
  allow_sets uuid[] not null default '{}',
  subscriptions uuid[] not null default '{}',
  created_at timestamptz not null default now()
);

create index agent_roles_by_user on public.agent_roles (user_id, name);

alter table public.agent_roles enable row level security;

create policy "own roles" on public.agent_roles for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

grant select, insert, update, delete on public.agent_roles to authenticated;

alter table public.chats add column roles uuid[] not null default '{}';

-- Which kept subscription a chat's row comes from; null for one made for
-- the chat alone (`subscribe`, its settings).
alter table public.chat_subscriptions
  add column from_role uuid references public.agent_subscriptions (id) on delete cascade;

create unique index chat_subscriptions_from_role
  on public.chat_subscriptions (chat_id, from_role) where from_role is not null;

-- [chat]'s rows from its roles made to be its roles' subscriptions: those
-- no role of it has any more taken, those new made, from now on — what
-- happened before is never told, as for any new subscription.
create function public.chat_roles_apply(chat uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  wanted uuid[];
begin
  select coalesce(array_agg(distinct s.id), '{}') into wanted
    from public.chats c
    join public.agent_roles r on r.id = any (c.roles) and r.user_id = c.user_id
    join public.agent_subscriptions s
      on s.id = any (r.subscriptions) and s.user_id = c.user_id
   where c.id = chat;
  delete from public.chat_subscriptions
   where chat_id = chat and from_role is not null
     and not (from_role = any (wanted));
  insert into public.chat_subscriptions
      (chat_id, user_id, source, target, events, note, from_role)
    select c.id, c.user_id, s.source, s.target, s.events, s.note, s.id
      from public.chats c
      join public.agent_subscriptions s on s.id = any (wanted)
     where c.id = chat
    on conflict (chat_id, from_role) where from_role is not null do nothing;
end;
$$;

create function public.chats_roles_changed()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform public.chat_roles_apply(new.id);
  return null;
end;
$$;

create trigger chats_roles_given after insert on public.chats
  for each row when (cardinality(new.roles) > 0)
  execute function public.chats_roles_changed();

create trigger chats_roles_changed after update of roles on public.chats
  for each row when (old.roles is distinct from new.roles)
  execute function public.chats_roles_changed();

-- A role's subscriptions changed, or the role deleted: each chat that has
-- it made to match.
create function public.agent_roles_changed()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  changed uuid := coalesce(new.id, old.id);
  chat uuid;
begin
  for chat in
    select c.id from public.chats c
     where changed = any (c.roles) and c.user_id = coalesce(new.user_id, old.user_id)
  loop
    perform public.chat_roles_apply(chat);
  end loop;
  return null;
end;
$$;

create trigger agent_roles_changed
  after update of subscriptions on public.agent_roles
  for each row when (old.subscriptions is distinct from new.subscriptions)
  execute function public.agent_roles_changed();

create trigger agent_roles_deleted after delete on public.agent_roles
  for each row execute function public.agent_roles_changed();

-- A kept subscription changed: so are the chats' rows from it. Another
-- repository is watched from now on, what was seen of the old one
-- forgotten; one left to each chat's folder keeps what the worker found.
create function public.agent_subscriptions_changed()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  update public.chat_subscriptions
     set events = new.events, note = new.note
   where from_role = new.id;
  if old.target is distinct from new.target then
    update public.chat_subscriptions
       set target = new.target, seen = null, error = null, created_at = now()
     where from_role = new.id;
  end if;
  return null;
end;
$$;

create trigger agent_subscriptions_changed after update on public.agent_subscriptions
  for each row execute function public.agent_subscriptions_changed();
