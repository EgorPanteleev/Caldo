-- What Claude may do without asking (asked 2026-11-30: "make the ability
-- to give permissions through ui"): Claude Code's own allow rules, such as
-- `Bash(gh pr merge *)`, written in the app — mostly from a command its
-- auto mode refused — and given to every Claude chat as it starts
-- (`--settings` permissions.allow). The auto mode's classifier refuses
-- without asking anyone, and settings.json is out of a chat's reach.

create table public.agent_allows (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  rule text not null check (length(btrim(rule)) between 1 and 500),
  created_at timestamptz not null default now(),
  unique (user_id, rule)
);

alter table public.agent_allows enable row level security;

create policy "own allows" on public.agent_allows for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

grant select, insert, delete on public.agent_allows to authenticated;
