begin;
select plan(20);

insert into auth.users (id, email)
values ('12111111-1111-4111-8111-111111111111', 'upgrade-handoffs@caldo.test');

-- Capture the rows a shipped client left before the assignment trigger.
alter table public.chats disable trigger task_assignment_order;
set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"12111111-1111-4111-8111-111111111111","role":"authenticated"}', true);

create function pg_temp.task(n integer) returns uuid language sql immutable as $$
  select ('15000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.chat(n integer) returns uuid language sql immutable as $$
  select ('25000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.worker() returns uuid language sql immutable as $$
  select 'baaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid
$$;

insert into public.workers (id, name) values (pg_temp.worker(), 'Upgrade worker');
select public.sync_push(jsonb_agg(jsonb_build_object(
  'tbl', 'tasks', 'uuid', pg_temp.task(n), 'updated_at', 1000,
  'data', jsonb_build_object('title', 'Upgrade task', 'done', 0,
    'due_at', '2026-12-18', 'notes', 'Notes from before the upgrade')
))) from generate_series(1, 5) n;

insert into public.chats (id, task_uuid, worker_id, agent, mode, state, preface, created_at)
select pg_temp.chat(n), pg_temp.task(n), pg_temp.worker(), 'codex', 'chat',
  case when n in (3, 4) then 'running' else 'waiting' end,
  'Original opening', clock_timestamp() - interval '1 day'
from generate_series(1, 5) n;

reset role;
alter table public.chats enable trigger task_assignment_order;
set local role authenticated;

-- The upgraded server publishes replacements for some tasks.
create function pg_temp.dispatch(n integer) returns jsonb language sql as $$
  select public.dispatch_task_chat(jsonb_build_object(
    'id', pg_temp.chat(n + 10), 'task_uuid', pg_temp.task(n),
    'worker_id', pg_temp.worker(), 'agent', 'codex', 'mode', 'chat',
    'state', 'waiting', 'preface', 'New opening'
  ), 'Codex', null, null, null, false)
$$;
create function pg_temp.claim(n integer, revision bigint default null, source text default 'waiting')
returns jsonb language sql as $$
  select public.claim_task_chat(pg_temp.chat(n), pg_temp.worker(), source, revision, 'chat')
$$;
create function pg_temp.report(n integer) returns boolean language sql as $$
  select public.report_task_chat(pg_temp.chat(n), pg_temp.worker(),
    pg_temp.chat(n + 50), 'review', 'Legacy answer')
$$;

select is(pg_temp.dispatch(1) ->> 'state', 'waiting', 'new assignment can be queued');
select is(pg_temp.claim(1), null::jsonb, 'superseded pre-upgrade waiting chat cannot start');
select is((select state from public.chats where id = pg_temp.chat(1)), 'ended',
  'superseded waiting chat visibly ends');
select is(pg_temp.claim(11) ->> 'state', 'running', 'the replacement can start');
create temp table pre_upgrade_due as select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(2);
select public.sync_push(jsonb_build_array(jsonb_build_object(
  'tbl', 'tasks', 'uuid', pg_temp.task(2), 'updated_at', 2000,
  'data', jsonb_build_object('due_at', '2027-01-18')
)));
select is(pg_temp.claim(2, (select seq from pre_upgrade_due)), null::jsonb,
  'a rescheduled pre-upgrade chat refuses the worker’s old due snapshot');
select is((select state from public.chats where id = pg_temp.chat(2)), 'waiting',
  'a stale pre-upgrade claim keeps the chat waiting');
select is(pg_temp.claim(2, (select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(2))) ->> 'state', 'running',
  'a current pre-upgrade due snapshot can start');
select is(pg_temp.claim(2), null::jsonb, 'a current pre-upgrade chat starts only once');
select ok(pg_temp.report(2), 'a current pre-upgrade chat writes back');
select ok(pg_temp.report(2), 'the report from before a worker restart is acknowledged again');
select is((select data ->> 'notes' from public.sync_rows where tbl = 'tasks' and uuid = pg_temp.task(2)),
  E'Notes from before the upgrade\n\nLegacy answer', 'a pre-upgrade answer is appended exactly once');
select ok(pg_temp.report(4), 'a chat already working before upgrade can write back');
select is((select data ->> 'notes' from public.sync_rows where tbl = 'tasks' and uuid = pg_temp.task(4)),
  E'Notes from before the upgrade\n\nLegacy answer', 'a busy legacy chat appends its answer');
select is((select data ->> 'agent_state' from public.sync_rows where tbl = 'tasks' and uuid = pg_temp.task(4)),
  'review', 'a busy legacy chat moves to review');
select is(pg_temp.dispatch(3) ->> 'state', 'waiting', 'new assignment can supersede a busy chat');
select is(pg_temp.report(3), true, 'a superseded busy chat settles without write-back');
delete from public.chats where id = pg_temp.chat(13);
select is(pg_temp.report(3), true, 'deleting the replacement does not revive its predecessor');
select is((select state from public.chats where id = pg_temp.chat(3)), 'running',
  'settling the report does not stop the old chat');
select is((select data ->> 'notes' from public.sync_rows where tbl = 'tasks' and uuid = pg_temp.task(3)),
  'Notes from before the upgrade', 'obsolete write-back leaves existing notes alone');

-- Starting immediately does not require the deferred scheduler's snapshot.
update public.chats set state = 'new' where id = pg_temp.chat(5);
select is(pg_temp.claim(5, source => 'new') ->> 'state', 'running',
  'manual start of a pre-upgrade chat needs no due snapshot');

select * from finish();
rollback;
