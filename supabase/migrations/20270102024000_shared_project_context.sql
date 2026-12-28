-- Upgrade the worker first. A live chat carries only project_id. The
-- worker resolves the project's sources before making a new workspace.
-- Deleting a project freezes its final words once, for its surviving chats.
create table public.agent_project_archives (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  snapshot jsonb not null,
  unique (user_id, id)
);
alter table public.agent_project_archives enable row level security;
revoke all on public.agent_project_archives from anon, authenticated;
grant select on public.agent_project_archives to authenticated;
create policy "own retired projects" on public.agent_project_archives for select to authenticated
  using (user_id = (select auth.uid()));

alter table public.chats add column project_archive_id uuid,
  add constraint chats_archive_owner foreign key (user_id, project_archive_id)
    references public.agent_project_archives(user_id, id);
create index chats_by_archive on public.chats (project_archive_id) where project_archive_id is not null;

-- Preserve already detached legacy chats, sharing identical copies within
-- the account. Keep only the label for list reads on older app versions.
insert into public.agent_project_archives(user_id, snapshot)
  select distinct user_id, project from public.chats
    where project_id is null and project is not null;
update public.chats c set project_archive_id = a.id,
  project = jsonb_build_object('name', a.snapshot->'name', 'colour', a.snapshot->'colour')
  from public.agent_project_archives a
  where c.project_id is null and c.user_id = a.user_id and c.project = a.snapshot;
update public.chats set project = null where project_id is not null and project is not null;

-- Older clients, offline openings and task dispatches can still send the
-- previous JSON. Discard it on entry, including on updates and subchats.
drop trigger subchat_project on public.chats;
create or replace function public.subchat_project()
returns trigger language plpgsql set search_path = '' as $$
declare
  parent record;
begin
  if tg_op = 'INSERT' and new.parent_id is not null then
    perform pg_advisory_xact_lock(hashtextextended('chat-project:' || new.user_id::text, 0));
    select project_id, project_archive_id, project into parent from public.chats
      where id = new.parent_id and user_id = new.user_id;
    if found then
      new.project_id := parent.project_id;
      new.project_archive_id := parent.project_archive_id;
      new.project := parent.project;
    end if;
  end if;
  if new.project_id is not null then
    if not exists (select from public.agent_projects where id = new.project_id and user_id = new.user_id) then
      raise exception 'Project unavailable' using errcode = '22023';
    end if;
    new.project_archive_id := null;
    new.project := null;
  elsif new.project is not null then
    new.project := jsonb_build_object('name', new.project->'name', 'colour', new.project->'colour');
  end if;
  return new;
end;
$$;
create trigger subchat_project before insert or update of project_id, project, project_archive_id, user_id
  on public.chats for each row execute function public.subchat_project();

create function public.archive_chat_project()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  saved uuid;
  label jsonb := jsonb_build_object('name', old.name, 'colour', old.colour);
begin
  -- No archive during account deletion or for a project with no chats.
  if not exists (select from auth.users where id = old.user_id)
    or not exists (select from public.chats where user_id = old.user_id and project_id = old.id) then
    return old;
  end if;
  insert into public.agent_project_archives(user_id, snapshot)
    values (old.user_id, label || jsonb_build_object(
      'source_project_id', old.id, 'instructions', old.instructions, 'sources', old.sources,
      'context', jsonb_build_array(jsonb_build_object('name', old.name, 'body', old.context))))
    returning id into saved;
  update public.chats set project_id = null, project_archive_id = saved, project = label
    where user_id = old.user_id and project_id = old.id;
  return old;
end;
$$;
revoke all on function public.archive_chat_project() from public, anon, authenticated;
create trigger archive_chat_project before delete on public.agent_projects
  for each row execute function public.archive_chat_project();

create function public.release_chat_archive()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.project_archive_id is not null and
      (tg_op = 'DELETE' or new.project_archive_id is distinct from old.project_archive_id) then
    perform from public.agent_project_archives where id = old.project_archive_id for update;
    delete from public.agent_project_archives a
      where a.id = old.project_archive_id and a.user_id = old.user_id
        and not exists (select from public.chats where project_archive_id = a.id);
  end if;
  return null;
end;
$$;
revoke all on function public.release_chat_archive() from public, anon, authenticated;
create trigger release_chat_archive after delete or update of project_id, project_archive_id on public.chats
  for each row when (old.project_archive_id is not null) execute function public.release_chat_archive();

create or replace function public.set_chat_project(p_chat uuid, p_project uuid, p_sources jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  me uuid := auth.uid();
  destination record;
  members uuid[];
  member uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('chat-project:' || me::text, 0));
  with recursive ancestors as (
    select id, parent_id from public.chats where id = p_chat and user_id = me
    union
    select c.id, c.parent_id from public.chats c join ancestors a on c.id = a.parent_id
      where c.user_id = me
  ), family as (
    select id from ancestors where parent_id is null
    union all
    select c.id from public.chats c join family f on c.parent_id = f.id
      where c.user_id = me
  )
  select array_agg(id order by id) into members from family;
  if members is null then
    raise exception 'Chat unavailable' using errcode = '22023';
  end if;

  select name, colour, sources into destination from public.agent_projects
    where id = p_project and user_id = me for share;
  if p_project is not null then
    if not found or destination.sources is distinct from p_sources then
      raise exception 'Project unavailable or folders changed' using errcode = '22023';
    end if;
  end if;

  -- Match the inbox lock order before updating any chat row.
  foreach member in array members loop
    perform pg_advisory_xact_lock(hashtextextended('chat-in:' || member::text, 0));
  end loop;
  with moved as (
    update public.chats set project_id = p_project, project_archive_id = null, project = null
      where user_id = me and id = any(members)
        and (project_id is distinct from p_project or project_archive_id is not null or project is not null)
      returning id, state
  )
  insert into public.chat_in (chat_id, kind, key)
    select id, 'settings', gen_random_uuid()::text from moved
      where state in ('new', 'running', 'asking', 'idle', 'finished', 'your_turn', 'limited');

  return jsonb_build_object('ids', members, 'name', destination.name, 'colour', destination.colour);
end;
$$;
