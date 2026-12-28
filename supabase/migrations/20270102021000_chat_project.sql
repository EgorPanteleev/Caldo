-- A child created from an older screen or an offline opening can arrive
-- during or after a move. Serialize those inserts with the family lookup.
create function public.subchat_project()
returns trigger language plpgsql set search_path = '' as $$
declare
  parent record;
begin
  perform pg_advisory_xact_lock(hashtextextended('chat-project:' || new.user_id::text, 0));
  select project_id, project into parent from public.chats
    where id = new.parent_id and user_id = new.user_id;
  if found and new.project_id is distinct from parent.project_id then
    new.project_id := parent.project_id;
    new.project := parent.project;
  end if;
  return new;
end;
$$;
revoke all on function public.subchat_project() from public;
create trigger subchat_project before insert on public.chats
  for each row when (new.parent_id is not null) execute function public.subchat_project();

-- The app may have loaded only a single member. Move the entire tree and
-- queue the worker's existing settings command in the same transaction.
create function public.set_chat_project(p_chat uuid, p_project uuid, p_sources jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  me uuid := auth.uid();
  destination public.agent_projects;
  snapshot jsonb;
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

  if p_project is not null then
    select * into destination from public.agent_projects
      where id = p_project and user_id = me for share;
    if not found or destination.sources is distinct from p_sources then
      raise exception 'Project unavailable or folders changed' using errcode = '22023';
    end if;
    -- Match Agents.snapshotOf, taking the latest instructions and info
    -- once, even when folder setup took several minutes.
    snapshot := jsonb_build_object(
      'name', trim(destination.name), 'colour', destination.colour,
      'sources', destination.sources,
      'context', case when trim(destination.context) = '' then '[]'::jsonb
        else jsonb_build_array(jsonb_build_object(
          'name', trim(destination.name), 'body', trim(destination.context))) end);
    if trim(destination.instructions) <> '' then
      snapshot := snapshot || jsonb_build_object('instructions', trim(destination.instructions));
    end if;
  end if;

  -- Match the inbox lock order before updating any chat row.
  foreach member in array members loop
    perform pg_advisory_xact_lock(hashtextextended('chat-in:' || member::text, 0));
  end loop;
  with moved as (
    update public.chats set project_id = p_project, project = snapshot
      where user_id = me and id = any(members)
        and (project_id is distinct from p_project or project is distinct from snapshot)
      returning id, state
  )
  insert into public.chat_in (chat_id, kind, key)
    select id, 'settings', gen_random_uuid()::text from moved
      where state in ('new', 'running', 'asking', 'idle', 'finished', 'your_turn', 'limited');

  return jsonb_build_object('ids', members, 'name', snapshot->'name', 'colour', snapshot->'colour');
end;
$$;
revoke all on function public.set_chat_project(uuid, uuid, jsonb) from public, anon;
grant execute on function public.set_chat_project(uuid, uuid, jsonb) to authenticated;
