begin;
select plan(15);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'ticks@caldo.test');

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
  "updated_at":1000,"data":{"title":"Before","done":0}}]');

create function pg_temp.tick(revision bigint)
returns boolean language sql as $$
  select public.sync_task_transition(revision,
    '{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
      "data":{"done":1,"tick_mark":"bbbbbbbb-0000-8000-8000-000000000001"}}',
    '{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000001",
      "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000001",
      "title":"Edited","done_at":3000}}');
$$;

create temp table original as select seq from public.sync_pull(0) where tbl = 'tasks';
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
  "updated_at":2000,"data":{"title":"Edited"}}]');
select is(pg_temp.tick((select seq from original)), false,
  'a change after reading invalidates the transition');
select is((select count(*) from public.sync_pull(0) where tbl = 'completions'), 0::bigint,
  'no log row was written for the rejected transition');

create temp table edited as select seq from public.sync_pull(0) where tbl = 'tasks';
select is(pg_temp.tick((select seq from edited)), true, 'the current revision can be completed');
select is(pg_temp.tick((select seq from edited)), false, 'retrying the original command has no effect');
select is((select data ->> 'title' from public.sync_pull(0) where tbl = 'tasks'),
  'Edited', 'completion preserves unrelated task fields');

select public.sync_push('[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000001",
  "updated_at":7000,"data":{"title":"Replayed","done_at":7000}}]');
select is((select data ->> 'done_at' from public.sync_pull(0) where tbl = 'completions'),
  '3000', 'a duplicate Done entry keeps its original snapshot');

create temp table done as select seq from public.sync_pull(0) where tbl = 'tasks';
select is(public.sync_task_transition((select seq from done),
  '{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001","data":{"done":0}}',
  '{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000001","deleted":true}'),
  true, 'undo changes the current task and removes its tick');
select public.sync_push('[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000001",
  "updated_at":8000,"data":{"title":"Replayed","done_at":8000}}]');
select is((select deleted from public.sync_pull(0) where tbl = 'completions'),
  true, 'a stale replica cannot restore an undone tick');

create temp table reopened as select seq from public.sync_pull(0) where tbl = 'tasks';
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
  "updated_at":9000,"deleted":true}]');
select is(pg_temp.tick((select seq from reopened)), false, 'a deleted task cannot be completed');
select is((select deleted from public.sync_pull(0) where tbl = 'tasks'),
  true, 'the stale action leaves the task deleted');

-- A guarded phone mutation can carry later notes alongside a stale tick.
-- Only the notes should arrive and the separately uploaded log stays absent.
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000002",
  "updated_at":1000,"data":{"title":"Before","done":0,"due_at":"2026-12-19"}}]');
create temp table old_due as select seq from public.sync_pull(0)
  where uuid = 'aaaaaaaa-0000-4000-8000-000000000002';
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000002",
  "updated_at":2000,"data":{"due_at":"2026-12-20"}}]');
create function pg_temp.offline_tick()
returns jsonb language sql as $$
  select public.sync_push_task_edits(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', 'aaaaaaaa-0000-4000-8000-000000000002',
    'edit', jsonb_build_object(
      'mutation_id', 'bbbbbbbb-0000-4000-8000-000000000003',
      'base_revision', (select seq from old_due), 'deleted', false,
      'tick_guard', '{"tick_mark":null,"done":0,"due_at":"2026-12-19"}'::jsonb,
      'fields', '{"tick_mark":"bbbbbbbb-0000-8000-8000-000000000002",
        "done":1,"due_at":"2026-12-21","notes":"Independent edit"}'::jsonb
    )
  ))) -> 0;
$$;
select is(pg_temp.offline_tick() #>> '{row,data,done}', '0',
  'a stale offline action cannot complete a rescheduled task');
select is(pg_temp.offline_tick() #>> '{row,data,due_at}', '2026-12-20',
  'rescheduling survives the stale patch');
select is(pg_temp.offline_tick() #>> '{row,data,notes}', 'Independent edit',
  'the independent edit still arrives');
select public.sync_push('[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000002",
  "updated_at":7000,"data":{"title":"Stale","done_at":7000}}]');
select is((select deleted from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002'), true,
  'a separately uploaded stale log stays absent');
select is((select count(*) from public.sync_pull(0)
  where tbl = 'completions' and not deleted), 0::bigint,
  'neither stale transition adds a Done entry');

select * from finish();
rollback;
