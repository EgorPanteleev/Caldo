begin;
select plan(45);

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
  select public.sync_push_task_changes(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', 'aaaaaaaa-0000-4000-8000-000000000002',
    'edit', jsonb_build_object(
      'mutation_id', 'bbbbbbbb-0000-4000-8000-000000000003',
      'base_revision', (select seq from old_due), 'deleted', false,
      'tick_guard', '{"tick_mark":null,"done":0,"due_at":"2026-12-19"}'::jsonb,
      'fields', '{"tick_mark":"bbbbbbbb-0000-8000-8000-000000000002",
        "done":1,"due_at":"2026-12-21","notes":"Independent edit"}'::jsonb,
      'ticks', '[
        {"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000002",
          "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000002","done_at":3000}},
        {"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000003",
          "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000002","done_at":3001}}
      ]'::jsonb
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

select is((select count(*) from public.sync_pull(0)
  where uuid in ('bbbbbbbb-0000-8000-8000-000000000002',
    'bbbbbbbb-0000-8000-8000-000000000003') and deleted), 2::bigint,
  'every discarded tick receives a tombstone');

select public.sync_push('[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000005",
  "updated_at":8001,"data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000002","done_at":8001}}]');
create function pg_temp.offline_undo(mutation uuid, guard_due text)
returns jsonb language sql as $$
  select public.sync_push_task_changes(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', 'aaaaaaaa-0000-4000-8000-000000000002',
    'edit', jsonb_build_object(
      'mutation_id', mutation, 'base_revision', (select seq from old_due), 'deleted', false,
      'tick_guard', jsonb_build_object('due_at', guard_due),
      'fields', '{"tick_mark":"undo-marker","due_at":"2026-12-19"}'::jsonb,
      'ticks', '[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000005",
        "deleted":true}]'::jsonb
    )
  ))) -> 0;
$$;
create temp table before_undo as select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000005';
select pg_temp.offline_undo('bbbbbbbb-0000-4000-8000-000000000004', '2026-12-19');
select is((select deleted from public.sync_pull((select seq from before_undo))
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000005'), false,
  'a rejected Undo republishes the live tick for the device that removed it');
select is(pg_temp.offline_undo('bbbbbbbb-0000-4000-8000-000000000005', '2026-12-20')
  #>> '{row,data,due_at}', '2026-12-19', 'a valid Undo applies its task transition');
select is((select deleted from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000005'), true,
  'a valid Undo removes its log in the same request');
create temp table removed as select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000005';
select pg_temp.offline_undo('bbbbbbbb-0000-4000-8000-000000000005', '2026-12-20');
select is((select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000005'),
  (select seq from removed), 'retrying an acknowledged Undo does not touch the log again');

-- Moving a task back restores its original occurrence and deterministic ID.
-- Only a newly accepted transition can replace the rejection marker.
create function pg_temp.valid_tick(mutation uuid)
returns jsonb language sql as $$
  select public.sync_push_task_changes(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', 'aaaaaaaa-0000-4000-8000-000000000002',
    'edit', jsonb_build_object(
      'mutation_id', mutation,
      'base_revision', (select seq from public.sync_pull(0)
        where uuid = 'aaaaaaaa-0000-4000-8000-000000000002'),
      'deleted', false,
      'tick_guard', '{"tick_mark":null,"done":0,"due_at":"2026-12-19"}'::jsonb,
      'fields', '{"tick_mark":"bbbbbbbb-0000-8000-8000-000000000002",
        "due_at":"2026-12-20"}'::jsonb,
      'ticks', '[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000002",
        "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000002","done_at":4000}}]'::jsonb
    )
  ))) -> 0;
$$;
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000002",
  "updated_at":10000,"data":{"tick_mark":null,"due_at":"2026-12-19"}}]');
select is(pg_temp.offline_tick() #>> '{row,data,due_at}', '2026-12-19',
  'retrying the rejected command after moving back leaves the task alone');
select is((select deleted from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002'), true,
  'retrying the rejected mutation cannot create a Done entry');
select is(pg_temp.valid_tick('bbbbbbbb-0000-4000-8000-000000000006')
  #>> '{row,data,due_at}', '2026-12-20', 'a new valid tick advances the restored occurrence');
select is((select data ->> 'done_at' from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002' and not deleted), '4000',
  'the accepted tick publishes its Done entry even after an earlier rejection');

create temp table valid_log as select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002';
select pg_temp.valid_tick('bbbbbbbb-0000-4000-8000-000000000006');
select is((select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002'),
  (select seq from valid_log), 'retrying the accepted mutation does not rewrite the log');
select is(public.sync_task_transition((select seq from public.sync_pull(0)
  where uuid = 'aaaaaaaa-0000-4000-8000-000000000002'),
  '{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000002",
    "data":{"due_at":"2026-12-19","tick_mark":"undone"}}',
  '{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000002","deleted":true}'),
  true, 'undo still retires a completion accepted after an earlier rejection');
select pg_temp.valid_tick('bbbbbbbb-0000-4000-8000-000000000006');
select public.sync_push('[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000002",
  "updated_at":20000,"data":{"done_at":4000}}]');
select is((select deleted from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000002'), true,
  'a retry and an unguarded upload cannot revive a genuine Undo tombstone');
select is((select data ->> 'due_at' from public.sync_pull(0)
  where uuid = 'aaaaaaaa-0000-4000-8000-000000000002'),
  '2026-12-19', 'retrying the accepted tick after Undo also leaves the task alone');

-- MCP checks a fresh revision and uses the same accepted log write.
select is(public.sync_task_transition((select seq from public.sync_pull(0)
  where uuid = 'aaaaaaaa-0000-4000-8000-000000000002'),
  '{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000002",
    "data":{"due_at":"2026-12-20","tick_mark":"bbbbbbbb-0000-8000-8000-000000000003"}}',
  '{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000003",
    "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000002","done_at":4001}}'),
  true, 'a successful revision-checked transition can settle a rejected log');
select is((select data ->> 'done_at' from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000003' and not deleted), '4001',
  'MCP replaces the rejection marker with the accepted Done entry');

-- An unbased bundled write can create a task, with one stable receipt.
create function pg_temp.first_tick(entry_id uuid)
returns jsonb language sql as $$
  select public.sync_push_task_changes(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', 'aaaaaaaa-0000-4000-8000-000000000003',
    'edit', jsonb_build_object(
      'mutation_id', entry_id, 'base_revision', 0,
      'deleted', false, 'initial_updated_at', 2000,
      'fields', '{"title":"First upload","due_at":"2026-12-15",
        "tick_mark":"bbbbbbbb-0000-8000-8000-000000000008"}'::jsonb,
      'ticks', '[{"tbl":"completions","uuid":"bbbbbbbb-0000-8000-8000-000000000008",
        "data":{"task_uuid":"aaaaaaaa-0000-4000-8000-000000000003","done_at":5000}}]'::jsonb
    )
  ))) -> 0;
$$;
create temp table first_receipt as select pg_temp.first_tick(
  'bbbbbbbb-0000-4000-8000-000000000008') as receipt;
select is((select receipt ->> 'applied' from first_receipt), 'true',
  'a first bundled task write creates the task');
select is((select data ->> 'done_at' from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000008' and not deleted), '5000',
  'the first task write creates its Done entry in the same request');

create temp table first_tick_seq as select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000008';
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000003",
  "updated_at":3000,"data":{"due_at":"2026-12-16"}}]');
create temp table first_retry as select pg_temp.first_tick(
  'bbbbbbbb-0000-4000-8000-000000000008') as receipt;
select is((select receipt ->> 'accepted_revision' from first_retry),
  (select receipt ->> 'accepted_revision' from first_receipt), 'a retry retains its first receipt');
select is((select receipt #>> '{row,data,due_at}' from first_retry), '2026-12-16',
  'an initial retry reports the current task without overwriting it');
select is((select seq from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000008'),
  (select seq from first_tick_seq), 'an initial retry does not republish its Done entry');

select is(pg_temp.first_tick('bbbbbbbb-0000-4000-8000-000000000009') ->> 'applied',
  'false', 'a different unbased command cannot overwrite an existing task');
select is((select data ->> 'due_at' from public.sync_pull(0)
  where uuid = 'aaaaaaaa-0000-4000-8000-000000000003'), '2026-12-16',
  'a different unbased command preserves the canonical schedule');
select throws_ok($sql$ select public.sync_push_task_changes(
  '[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000003",
     "updated_at":6000,"data":{"due_at":"2026-12-14"},"ticks":[]}]'
)$sql$, '22023', 'task completion logs require a mutation',
  'the raw task and tick bundle cannot fall back to timestamp order');

-- An upgraded device may still have the observed task but no server revision.
create function pg_temp.upgrade_tick(task_id uuid, mutation uuid, tick_id uuid)
returns jsonb language sql as $$
  select public.sync_push_task_changes(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', task_id,
    'edit', jsonb_build_object(
      'mutation_id', mutation, 'base_revision', 0,
      'deleted', false, 'initial_updated_at', 5000,
      'initial_baseline', '{}'::jsonb,
      'initial_data', '{"title":"Offline title","done":1,"due_at":"2026-12-14"}'::jsonb,
      'tick_guard', '{"tick_mark":null,"done":0,"due_at":"2026-12-14"}'::jsonb,
      'fields', jsonb_build_object('title', 'Offline title', 'done', 1, 'tick_mark', tick_id),
      'ticks', jsonb_build_array(jsonb_build_object(
        'tbl', 'completions', 'uuid', tick_id,
        'data', jsonb_build_object('task_uuid', task_id, 'done_at', 5000)
      ))
    )
  ))) -> 0;
$$;
select public.sync_push('[
  {"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000004","updated_at":1000,
    "data":{"title":"Before","done":0,"due_at":"2026-12-14"}},
  {"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000005","updated_at":2000,
    "data":{"title":"Before","done":0,"due_at":"2026-12-24","notes":"Remote notes"}}
]');
create temp table upgraded as select pg_temp.upgrade_tick(
  'aaaaaaaa-0000-4000-8000-000000000004', 'bbbbbbbb-0000-4000-8000-000000000010',
  'bbbbbbbb-0000-8000-8000-000000000010') as receipt;
select is((select receipt #>> '{row,data,title}' from upgraded), 'Offline title',
  'an upgraded device retains its independent rename');
select is((select receipt #>> '{row,data,done}' from upgraded), '1',
  'an unchanged cloud occurrence accepts the upgraded device completion');
select is((select data ->> 'done_at' from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000010' and not deleted), '5000',
  'the matching completion publishes one Done entry');

create temp table upgraded_stale as select pg_temp.upgrade_tick(
  'aaaaaaaa-0000-4000-8000-000000000005', 'bbbbbbbb-0000-4000-8000-000000000011',
  'bbbbbbbb-0000-8000-8000-000000000011') as receipt;
select is((select receipt #>> '{row,data,title}' from upgraded_stale), 'Offline title',
  'a stale completion still carries the independent rename');
select is((select receipt #> '{row,data}' from upgraded_stale),
  '{"title":"Offline title","done":0,"due_at":"2026-12-24","notes":"Remote notes"}'::jsonb,
  'a competing reschedule and its independent notes survive the upgraded patch');
select is((select deleted from public.sync_pull(0)
  where uuid = 'bbbbbbbb-0000-8000-8000-000000000011'), true,
  'the rejected upgraded completion leaves no visible Done entry');
select is(pg_temp.upgrade_tick(
  'aaaaaaaa-0000-4000-8000-000000000004', 'bbbbbbbb-0000-4000-8000-000000000010',
  'bbbbbbbb-0000-8000-8000-000000000010') ->> 'accepted_revision',
  (select receipt ->> 'accepted_revision' from upgraded),
  'the upgraded first write retains its accepted revision on retry');

select * from finish();
rollback;
