-- Check the old passage under the same row lock as the replacement. Edits
-- to other passages can proceed even if the version has changed meanwhile.
create function public.edit_project_info(
  p_project uuid, p_old text, p_new text, p_chat uuid default null,
  p_version integer default null, p_from_chat boolean default false,
  p_computer text default null
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  me uuid := auth.uid();
  words text;
  current_version integer;
  start_at integer;
  edited text;
begin
  if (p_old is null and p_version is null) or p_old = '' or p_new is null then
    raise exception 'Give the original passage or the version being replaced' using errcode = '22023';
  end if;
  -- Match set_chat_project's lock order. Never apply a chat's implicit
  -- edit to a project it left between looking it up and sending the edit.
  if p_from_chat then
    perform pg_advisory_xact_lock(hashtextextended('chat-project:' || me::text, 0));
    if not exists (select from public.chats where id = p_chat and user_id = me
                   and project_id = p_project) then
      return jsonb_build_object('status', 'moved');
    end if;
  end if;
  select context, version into words, current_version from public.agent_projects
    where id = p_project and user_id = me for update;
  if not found or (p_version is not null and p_version <> current_version) then
    return jsonb_build_object('status', 'stale');
  end if;
  if p_old is null then
    -- Whole-document edits must name the version the caller actually read.
    edited := p_new;
  else
    start_at := strpos(words, p_old);
    if start_at = 0 then
      return jsonb_build_object('status', 'missing');
    end if;
    -- Start a character later so overlapping matches also count.
    if strpos(substr(words, start_at + 1), p_old) > 0 then
      return jsonb_build_object('status', 'ambiguous');
    end if;
    edited := overlay(words placing p_new from start_at for length(p_old));
  end if;
  if edited = words then
    return jsonb_build_object('status', 'unchanged', 'version', current_version);
  end if;
  update public.agent_projects set context = edited,
    changed_by = coalesce('chat:' || p_chat::text, 'computer:' || p_computer, 'assistant')
    where id = p_project and user_id = me
    returning version into current_version;
  return jsonb_build_object('status', 'saved', 'version', current_version, 'length', length(edited));
end;
$$;
revoke all on function public.edit_project_info(uuid,text,text,uuid,integer,boolean,text) from public, anon;
grant execute on function public.edit_project_info(uuid,text,text,uuid,integer,boolean,text) to authenticated;
