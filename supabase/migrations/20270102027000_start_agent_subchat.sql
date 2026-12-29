-- Agent-created children use the same chat and role triggers as the app.
-- Keep the parent's permission and role grants stable through the insert.
create function public.start_agent_subchat(
  p_parent uuid, p_launch_permission text, p_launch_sets uuid[], p_child jsonb
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  me uuid := auth.uid();
  parent public.chats;
  child public.chats;
  role_row public.agent_roles;
  available uuid[];
  requested uuid[];
  found_roles uuid[] := '{}'::uuid[];
  levels constant text[] := '{read,ask,worktree,full}'::text[];
  ceiling text;
  made uuid;
begin
  perform pg_advisory_xact_lock(hashtextextended('chat-project:' || me::text, 0));
  select * into parent from public.chats
    where id = p_parent and user_id = me for update;
  if not found or parent.state in ('ended','failed') or parent.worker_id is null then
    raise exception 'The calling chat is unavailable.' using errcode = '42501';
  end if;
  -- Match Reach.of, including legacy provider modes.
  ceiling := case
    when parent.permission in ('read','plan','read-only') then 'read'
    when parent.permission in ('ask','manual','default','acceptEdits','untrusted','on-request') then 'ask'
    when parent.permission in ('full','bypassPermissions','full-access') then 'full'
    else 'worktree' end;
  child := jsonb_populate_record(null::public.chats, p_child);
  if p_launch_permission is distinct from ceiling
      or coalesce(array_position(levels, child.permission), 99) > array_position(levels, ceiling)
      or child.worker_id is distinct from parent.worker_id
      or child.agent is null or child.agent not in ('claude','codex') then
    raise exception 'Invalid subchat permission, worker or agent. Check the current chat settings.' using errcode = '42501';
  end if;
  child.roles := coalesce(child.roles, '{}');
  child.allow_sets := coalesce(child.allow_sets, '{}');
  available := parent.allow_sets;
  requested := child.allow_sets;
  for role_row in select * from public.agent_roles
      where user_id = me and id = any(parent.roles || child.roles)
      order by id for share loop
    found_roles := array_append(found_roles, role_row.id);
    if role_row.id = any(parent.roles) then
      available := available || role_row.allow_sets;
    end if;
    if role_row.id = any(child.roles) then
      requested := requested || role_row.allow_sets;
    end if;
  end loop;
  if not (child.roles <@ found_roles and requested <@ available
          and requested <@ coalesce(p_launch_sets, '{}')) then
    raise exception 'Role or permission set unavailable to the calling agent.' using errcode = '42501';
  end if;
  if child.account is not null then
    perform from public.agent_accounts where id = child.account and user_id = me
      and worker_id = parent.worker_id and agent = child.agent and state = 'ready' for share;
    if not found then
      raise exception 'The selected login is unavailable.' using errcode = '42501';
    end if;
  end if;
  if (select count(*) from public.chats where parent_id = parent.id
      and state in ('new','running','asking')) >= 8 then
    raise exception 'This chat already has eight active subchats.' using errcode = '22023';
  end if;
  insert into public.chats (parent_id, worker_id, project_id, language, cols, rows,
      mode, agent, account, title, prompt, model, effort, permission,
      plugins, skills, rules, roles, allow_sets)
    values (parent.id, parent.worker_id, parent.project_id, parent.language, parent.cols, parent.rows,
      'chat', child.agent, child.account, coalesce(child.title,''), child.prompt, child.model,
      child.effort, child.permission, child.plugins, coalesce(child.skills,'[]'),
      coalesce(child.rules,'[]'), child.roles, child.allow_sets)
    returning id into made;
  return jsonb_build_object('id', made, 'model', child.model);
end;
$$;
revoke all on function public.start_agent_subchat(uuid,text,uuid[],jsonb) from public, anon;
grant execute on function public.start_agent_subchat(uuid,text,uuid[],jsonb) to authenticated;
