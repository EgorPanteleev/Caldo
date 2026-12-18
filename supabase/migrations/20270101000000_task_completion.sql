-- A remote task action must use the revision it actually read. The check
-- and Done log change share the lock and transaction used by normal sync.
create function public.sync_task_transition(
  expected_revision bigint, task_row jsonb, log_row jsonb default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  task_id uuid := (task_row ->> 'uuid')::uuid;
  held public.sync_rows%rowtype;
  log_at bigint;
  changes jsonb;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  if task_row ->> 'tbl' is distinct from 'tasks'
     or task_id is null or expected_revision is null
     or jsonb_typeof(task_row -> 'data') is distinct from 'object'
     or coalesce((task_row ->> 'deleted')::boolean, false) then
    raise exception 'invalid task transition' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  select * into held from public.sync_rows
    where user_id = me and tbl = 'tasks' and uuid = task_id;
  if not found or held.deleted or held.seq <> expected_revision then
    return false;
  end if;

  changes := jsonb_build_array(
    task_row || jsonb_build_object('updated_at', held.updated_at + 1)
  );
  if log_row is not null then
    if log_row ->> 'tbl' is distinct from 'completions' then
      raise exception 'invalid task completion log' using errcode = '22023';
    end if;
    select updated_at into log_at from public.sync_rows
      where user_id = me and tbl = 'completions'
        and uuid = (log_row ->> 'uuid')::uuid;
    changes := changes || jsonb_build_array(log_row || jsonb_build_object(
      'updated_at', greatest(coalesce(log_at + 1, 0), held.updated_at + 1)
    ));
  end if;
  perform public.sync_push(changes);
  return true;
end
$$;

revoke execute on function public.sync_task_transition(bigint, jsonb, jsonb)
  from public, anon;
grant execute on function public.sync_task_transition(bigint, jsonb, jsonb)
  to authenticated;

-- New tick UUIDs are derived from the occurrence. Another device can replay
-- the same tick later, even after it was undone. Keep the original snapshot
-- or tombstone and advance only seq so the replaying device learns it.
create function public.keep_task_completion()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if old.tbl = 'completions' and substr(old.uuid::text, 15, 1) = '8'
     and not new.deleted then
    new.data := old.data;
    new.deleted := old.deleted;
    new.updated_at := old.updated_at;
  end if;
  return new;
end
$$;

revoke execute on function public.keep_task_completion() from public, anon, authenticated;
create trigger keep_task_completion before update on public.sync_rows
  for each row when (old.tbl = 'completions') execute function public.keep_task_completion();

-- Local clients still use the revision RPC for offline changes. Completion
-- fields are one transition; independent edits can still follow the usual
-- patch rules when another writer changed the occurrence first.
alter function public.sync_push_task_edits(jsonb) rename to sync_push_task_edits_rows;
revoke execute on function public.sync_push_task_edits_rows(jsonb) from authenticated;

create function public.sync_push_task_edits(rows jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
  entry jsonb;
  edit jsonb;
  guard jsonb;
  marker text;
  held public.sync_rows%rowtype;
  guarded_rows jsonb := '[]'::jsonb;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  for entry in select * from jsonb_array_elements(rows) loop
    edit := entry -> 'edit';
    guard := edit -> 'tick_guard';
    if guard is not null and jsonb_typeof(guard) = 'object'
       and entry ->> 'tbl' = 'tasks'
       and not exists (select 1 from public.task_sync_receipts
         where user_id = me and mutation_id = (edit ->> 'mutation_id')::uuid) then
      select * into held from public.sync_rows
        where user_id = me and tbl = 'tasks' and uuid = (entry ->> 'uuid')::uuid;
      if found and (held.deleted or exists (
        select 1 from jsonb_each(guard) as g
        where coalesce(held.data -> g.key, 'null'::jsonb) <> g.value
      )) then
        marker := edit #>> '{fields,tick_mark}';
        if marker is not null and marker is distinct from held.data ->> 'tick_mark'
           and marker ~ '^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$' then
          -- A discarded offline completion may arrive later as a log row.
          -- A tombstone prevents it from creating a phantom tick. A tick
          -- already in the log belongs to an earlier valid transition.
          insert into public.sync_rows (user_id, tbl, uuid, updated_at, deleted)
            values (me, 'completions', marker::uuid, held.updated_at + 1, true)
            on conflict (user_id, tbl, uuid) do nothing;
        end if;
        entry := jsonb_set(entry, '{edit,fields}', (edit -> 'fields') - array[
          'tick_mark', 'done', 'completed_at', 'due_at', 'has_time', 'repeat_rule',
          'snoozed_until', 'started_at', 'agent_state', 'subtasks'
        ]);
      end if;
    end if;
    guarded_rows := guarded_rows || jsonb_build_array(entry);
  end loop;
  return public.sync_push_task_edits_rows(guarded_rows);
end
$$;

revoke execute on function public.sync_push_task_edits(jsonb) from public, anon;
grant execute on function public.sync_push_task_edits(jsonb) to authenticated;
