-- Existing clients keep sync_push/sync_pull. The feed's seq is also the
-- server revision. This RPC adds idempotent field patches for known tasks.
create table public.task_sync_receipts (
  user_id uuid not null references auth.users (id) on delete cascade,
  mutation_id uuid not null,
  task_uuid uuid not null,
  revision bigint not null,
  applied boolean not null,
  primary key (user_id, mutation_id)
);
alter table public.task_sync_receipts enable row level security;
revoke all on public.task_sync_receipts from anon, authenticated;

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
  key uuid;
  task uuid;
  base bigint;
  gone boolean;
  fields jsonb;
  held public.sync_rows%rowtype;
  receipt public.task_sync_receipts%rowtype;
  acks jsonb := '[]'::jsonb;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  -- Same lock as legacy writers. Commit order decides overlapping fields
  -- even when both mutations are based on the same revision.
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  for entry in select * from jsonb_array_elements(rows) loop
    edit := entry -> 'edit';
    if edit is null then
      perform public.sync_push(jsonb_build_array(entry));
      continue;
    end if;
    key := (edit ->> 'mutation_id')::uuid;
    task := (entry ->> 'uuid')::uuid;
    base := (edit ->> 'base_revision')::bigint;
    gone := (edit ->> 'deleted')::boolean;
    fields := edit -> 'fields';
    if entry ->> 'tbl' is distinct from 'tasks' or key is null
       or task is null or base is null or base <= 0 or gone is null
       or (not gone and jsonb_typeof(fields) is distinct from 'object') then
      raise exception 'invalid task edit' using errcode = '22023';
    end if;
    select * into held from public.sync_rows
      where user_id = me and tbl = 'tasks' and uuid = task;
    select * into receipt from public.task_sync_receipts
      where user_id = me and mutation_id = key;
    if found then
      if receipt.task_uuid <> task then
        raise exception 'mutation belongs to another task' using errcode = '22023';
      end if;
    else
      if held.seq is null or base > held.seq then
        raise exception 'unknown task revision' using errcode = '22023';
      end if;
      -- A stale patch cannot revive a deletion. A client that has seen a
      -- tombstone can explicitly restore the full task at that revision.
      receipt.applied := not held.deleted or (not gone and base = held.seq);
      if receipt.applied and
         (gone or held.deleted or fields <> '{}'::jsonb) then
        update public.sync_rows
          set data = case when gone then null
                         else coalesce(held.data, '{}'::jsonb) || fields end,
              deleted = gone,
              -- Legacy clients still compare millisecond stamps. Give
              -- them a different, increasing stamp for each real write.
              updated_at = greatest(
                held.updated_at + 1,
                (extract(epoch from clock_timestamp()) * 1000)::bigint
              ),
              seq = nextval('public.sync_seq')
          where user_id = me and tbl = 'tasks' and uuid = task
          returning * into held;
      end if;
      insert into public.task_sync_receipts (user_id, mutation_id, task_uuid, revision, applied)
        values (me, key, task, held.seq, receipt.applied) returning * into receipt;
    end if;
    acks := acks || jsonb_build_array(jsonb_build_object(
      'mutation_id', key,
      'accepted_revision', receipt.revision,
      'applied', receipt.applied,
      'row', to_jsonb(held) - 'user_id'
    ));
  end loop;
  return acks;
end
$$;

revoke execute on function public.sync_push_task_edits(jsonb) from public, anon;
grant execute on function public.sync_push_task_edits(jsonb) to authenticated;
