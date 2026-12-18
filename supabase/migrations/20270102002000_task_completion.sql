-- The pull feed still uses a tombstone to remove a rejected optimistic log.
-- Only a later accepted transition may replace that placeholder.
alter table public.sync_rows add column rejected_tick boolean not null default false;

-- New tick UUIDs are derived from the occurrence. Another device can replay
-- the same tick later, even after it was undone. Keep the original snapshot
-- or tombstone and advance only seq so the replaying device learns it.
create function public.keep_task_completion()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if old.tbl = 'completions' and not new.deleted
     and (new.rejected_tick
          or (not old.rejected_tick and substr(old.uuid::text, 15, 1) = '8')) then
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

-- A completion and its log travel together, even across a batch boundary.
-- On a rejected transition, publish the existing log or a tombstone so
-- the editing client can bring its optimistic log back into line.
create function public.settle_task_ticks(
  task_id uuid, ticks jsonb, applied boolean, task_at bigint
)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  entry jsonb;
  tick_id uuid;
  gone boolean;
  tick_at bigint;
  held public.sync_rows%rowtype;
begin
  for entry in select * from jsonb_array_elements(coalesce(ticks, '[]'::jsonb)) loop
    tick_id := (entry ->> 'uuid')::uuid;
    gone := coalesce((entry ->> 'deleted')::boolean, false);
    if tick_id is null or entry ->> 'tbl' is distinct from 'completions'
       or (not gone and entry #>> '{data,task_uuid}' is distinct from task_id::text) then
      raise exception 'invalid task completion log' using errcode = '22023';
    end if;
    select * into held from public.sync_rows
      where user_id = me and tbl = 'completions' and uuid = tick_id;
    if held.data ->> 'task_uuid' is not null
       and held.data ->> 'task_uuid' <> task_id::text then
      raise exception 'completion belongs to another task' using errcode = '22023';
    end if;
    if applied then
      tick_at := greatest(coalesce(held.updated_at + 1, 0), task_at);
      if held.rejected_tick then
        -- Only this accepted transition clears the marker. Ordinary sync_push
        -- leaves the marker in place and the trigger keeps the row deleted.
        update public.sync_rows
          set data = case when gone then null else entry -> 'data' end,
              updated_at = tick_at, deleted = gone, rejected_tick = false,
              seq = nextval('public.sync_seq')
          where user_id = me and tbl = 'completions' and uuid = tick_id;
      else
        perform public.sync_push(jsonb_build_array(
          entry || jsonb_build_object('updated_at', tick_at)
        ));
      end if;
    elsif held.uuid is not null then
      update public.sync_rows set seq = nextval('public.sync_seq')
        where user_id = me and tbl = 'completions' and uuid = tick_id;
    elsif not gone then
      insert into public.sync_rows (user_id, tbl, uuid, updated_at, deleted, rejected_tick)
        values (me, 'completions', tick_id, task_at, true, true);
    end if;
  end loop;
end
$$;

revoke execute on function public.settle_task_ticks(uuid, jsonb, boolean, bigint)
  from public, anon, authenticated;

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

  perform public.sync_push(jsonb_build_array(
    task_row || jsonb_build_object('updated_at', held.updated_at + 1)
  ));
  if log_row is not null then
    perform public.settle_task_ticks(
      task_id, jsonb_build_array(log_row), true, held.updated_at + 1
    );
  end if;
  return true;
end
$$;

revoke execute on function public.sync_task_transition(bigint, jsonb, jsonb)
  from public, anon;
grant execute on function public.sync_task_transition(bigint, jsonb, jsonb)
  to authenticated;

-- Revision zero is a create guarded by the absence of the task. Record
-- its receipt before releasing the account lock, just like a known edit.
create function public.sync_create_task_with_ticks(task_id uuid, edit jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  key uuid := (edit ->> 'mutation_id')::uuid;
  gone boolean := (edit ->> 'deleted')::boolean;
  stamp bigint := (edit ->> 'initial_updated_at')::bigint;
  fields jsonb := coalesce(edit -> 'initial_data', edit -> 'fields');
  held public.sync_rows%rowtype;
  saved public.task_sync_receipts%rowtype;
  accepted boolean;
begin
  if key is null or task_id is null or gone is null or stamp is null
     or (not gone and jsonb_typeof(fields) is distinct from 'object') then
    raise exception 'invalid initial task edit' using errcode = '22023';
  end if;
  select * into held from public.sync_rows
    where user_id = me and tbl = 'tasks' and uuid = task_id;
  select * into saved from public.task_sync_receipts
    where user_id = me and mutation_id = key;
  if not found then
    accepted := held.uuid is null;
    if accepted then
      insert into public.sync_rows (user_id, tbl, uuid, data, updated_at, deleted)
        values (me, 'tasks', task_id, case when gone then null else fields end, stamp, gone)
        returning * into held;
    end if;
    perform public.settle_task_ticks(task_id, edit -> 'ticks', accepted, held.updated_at);
    insert into public.task_sync_receipts (user_id, mutation_id, task_uuid, revision, applied)
      values (me, key, task_id, held.seq, accepted) returning * into saved;
  elsif saved.task_uuid <> task_id then
    raise exception 'mutation belongs to another task' using errcode = '22023';
  end if;
  return jsonb_build_object(
    'mutation_id', key, 'accepted_revision', saved.revision, 'applied', saved.applied,
    'row', to_jsonb(held) - 'user_id'
  );
end
$$;

revoke execute on function public.sync_create_task_with_ticks(uuid, jsonb)
  from public, anon, authenticated;

-- Keep the existing revision RPC as-is for earlier clients. This endpoint
-- adds task occurrence guards and log effects to the same locked write.
create function public.sync_push_task_changes(rows jsonb)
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
  baseline jsonb;
  held public.sync_rows%rowtype;
  prior boolean;
  matches boolean;
  acks jsonb := '[]'::jsonb;
  receipt jsonb;
  task_id uuid;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  for entry in select * from jsonb_array_elements(rows) loop
    edit := entry -> 'edit';
    if edit is null then
      if entry ? 'ticks' then
        raise exception 'task completion logs require a mutation' using errcode = '22023';
      end if;
      perform public.sync_push(jsonb_build_array(entry));
      continue;
    end if;
    if entry ->> 'tbl' is distinct from 'tasks' then
      raise exception 'invalid task edit' using errcode = '22023';
    end if;
    task_id := (entry ->> 'uuid')::uuid;
    prior := exists (select 1 from public.task_sync_receipts
      where user_id = me and mutation_id = (edit ->> 'mutation_id')::uuid);
    if (edit ->> 'base_revision')::bigint = 0 then
      baseline := edit -> 'initial_baseline';
      select * into held from public.sync_rows
        where user_id = me and tbl = 'tasks' and uuid = task_id;
      if prior or held.uuid is null or held.deleted
         or jsonb_typeof(baseline) is distinct from 'object' then
        receipt := public.sync_create_task_with_ticks(task_id, edit);
        acks := acks || jsonb_build_array(receipt);
        continue;
      end if;
      -- A legacy snapshot supplies the original field diff and occurrence.
      -- Learn the row revision under the lock without replacing that guard.
      edit := jsonb_set(edit, '{base_revision}', to_jsonb(held.seq));
      if (baseline ->> 'updated_at')::bigint >= held.updated_at then
        edit := jsonb_set(edit, '{fields}', (baseline -> 'data') || (edit -> 'fields'));
      end if;
      entry := jsonb_set(entry, '{edit}', edit);
    end if;
    guard := edit -> 'tick_guard';
    matches := true;
    if jsonb_typeof(guard) = 'object' and not prior then
      select * into held from public.sync_rows
        where user_id = me and tbl = 'tasks' and uuid = task_id;
      if found and (held.deleted or exists (
        select 1 from jsonb_each(guard) as g
        where coalesce(held.data -> g.key, 'null'::jsonb) <> g.value
      )) then
        matches := false;
        entry := jsonb_set(entry, '{edit,fields}', (edit -> 'fields') - array[
          'tick_mark', 'done', 'completed_at', 'due_at', 'has_time', 'repeat_rule',
          'snoozed_until', 'started_at', 'agent_state', 'subtasks'
        ]);
      end if;
    end if;
    receipt := public.sync_push_task_edits(jsonb_build_array(entry)) -> 0;
    acks := acks || jsonb_build_array(receipt);
    if not prior and edit -> 'ticks' is not null then
      perform public.settle_task_ticks(
        task_id, edit -> 'ticks', matches and (receipt ->> 'applied')::boolean,
        (receipt #>> '{row,updated_at}')::bigint
      );
    end if;
  end loop;
  return acks;
end
$$;

revoke execute on function public.sync_push_task_changes(jsonb) from public, anon;
grant execute on function public.sync_push_task_changes(jsonb) to authenticated;
