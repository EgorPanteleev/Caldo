-- Permission sets (asked 2026-11-30: "add a set of permissions, so i can
-- add it to the chat, cause i bored of every chat asks for some
-- permissions"): Claude Code allow rules kept under a name — "Flutter",
-- "GitHub" — and chosen for a chat, on its form or in its settings, beside
-- those every chat has (`agent_allows`).
--
-- A chat keeps the sets' ids (`chats.allow_sets`), not their rules, unlike
-- its rules: a set is read afresh at each start of its program, so a rule
-- added to a set reaches every chat that has it the next time it starts.

create table public.agent_allow_sets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 100),
  rules text[] not null default '{}' check (cardinality(rules) <= 500),
  created_at timestamptz not null default now()
);

create index agent_allow_sets_by_user on public.agent_allow_sets (user_id, name);

alter table public.agent_allow_sets enable row level security;

create policy "own allow sets" on public.agent_allow_sets for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

grant select, insert, update, delete on public.agent_allow_sets to authenticated;

alter table public.chats add column allow_sets uuid[] not null default '{}';
