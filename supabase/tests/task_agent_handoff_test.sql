begin;
select plan(78);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'handoffs@caldo.test'),
  ('22222222-2222-4222-8222-222222222222', 'other@caldo.test');

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);
insert into public.workers (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'Stand-in');

create function pg_temp.task(n integer) returns uuid language sql immutable as $$
  select ('10000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.chat(n integer) returns uuid language sql immutable as $$
  select ('20000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.edit(n integer, patch jsonb, gone boolean default false)
returns void language sql as $$
  select public.sync_push(jsonb_build_array(jsonb_build_object(
    'tbl','tasks', 'uuid',pg_temp.task(n), 'data',patch, 'deleted',gone,
    'updated_at', coalesce((select updated_at + 1 from public.sync_rows
      where tbl = 'tasks' and uuid = pg_temp.task(n)), 1000)
  )));
$$;
create function pg_temp.field(n integer, name text) returns text language sql as $$
  select data ->> name from public.sync_rows where tbl = 'tasks' and uuid = pg_temp.task(n)
$$;
create function pg_temp.dispatch(
  n integer, ticket integer, completed bigint default null, mark text default null,
  reopened text default null, cancel boolean default false, remove boolean default false
) returns jsonb language sql as $$
  select public.dispatch_task_chat(jsonb_build_object(
    'id', pg_temp.chat(ticket), 'task_uuid', pg_temp.task(n),
    'worker_id','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'agent','codex',
    'preface','Please report back', 'mode','chat', 'state','waiting'
  ), 'Codex', completed, mark, reopened, cancel, remove)
$$;
create function pg_temp.claim(ticket integer, revision bigint default null, mode text default null)
returns jsonb language sql as $$
  select public.claim_task_chat(
    pg_temp.chat(ticket), 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'waiting', revision, mode
  )
$$;
create function pg_temp.report(
  ticket integer, n integer, stand text, note text default null
) returns boolean language sql as $$
  select public.report_task_chat(pg_temp.chat(ticket),
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
    ('30000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid,
    stand, note)
$$;

select pg_temp.edit(1, '{"title":"Before edit","notes":"Original","done":0}');
select pg_temp.edit(1, '{"title":"Current title"}');
select is(pg_temp.dispatch(1, 1) ->> 'title', 'Current title', 'assignment uses the current task');
select is(pg_temp.dispatch(1, 1) ->> 'preface', 'Please report back', 'keeps user instructions');
select is((select count(*) from public.chats where task_uuid = pg_temp.task(1)), 1::bigint,
  'retrying a lost response does not duplicate dispatch');
select is(pg_temp.field(1, 'agent_state'), 'waiting', 'acceptance marks the task once');
select is(pg_temp.claim(1) ->> 'state', 'running', 'the worker claims the task chat');
select is(pg_temp.claim(1), null::jsonb, 'duplicate claim cannot run it a second time');
select ok(pg_temp.report(1, 1, 'working'), 'worker can write its progress');
select pg_temp.edit(1, '{"notes":"Edited from phone","title":"Renamed in flight"}');
select ok(pg_temp.report(1, 2, 'review', '— Codex —
Answer'), 'publish the first answer');
select ok(pg_temp.report(1, 2, 'review', '— Codex —
Answer'), 'lost answer receipt is safe to retry');
select ok(pg_temp.report(1, 3, 'review', 'An unrelated later turn'), 'later answers stay in chat');
select ok(pg_temp.report(1, 4, 'failed', 'Closed after review'), 'closing chat does not revoke review');
select is(pg_temp.field(1, 'notes'), E'Edited from phone\n\n— Codex —\nAnswer', 'append once to current notes');
select is(pg_temp.field(1, 'title'), 'Renamed in flight', 'write-back keeps unrelated edits');
select is(pg_temp.field(1, 'agent_state'), 'review', 'the answer stays for review');
select is(pg_temp.field(1, 'done'), '0', 'answers never tick the task');

select pg_temp.edit(2, '{"title":"Later","done":0}');
select isnt(pg_temp.dispatch(2, 2), null::jsonb, 'queue a deferred task');
select pg_temp.edit(2, '{"done":1,"completed_at":100,"tick_mark":"from-app"}');
select is(pg_temp.claim(2), null::jsonb, 'a completed task cannot be started from a queued chat');
select is((select state from public.chats where id = pg_temp.chat(2)), 'ended', 'cancelled start is visible');
select ok(pg_temp.report(2, 5, 'review', 'Late'), 'a late report settles without a task write');
select is(pg_temp.field(2, 'notes'), null, 'a late answer leaves completed notes alone');

select pg_temp.edit(3, '{"title":"Deleted","done":0}');
select pg_temp.edit(3, null, true);
select is(pg_temp.dispatch(3, 3), null::jsonb, 'deletion before dispatch is a final decision');
select is((select count(*) from public.chats where id = pg_temp.chat(3)), 0::bigint, 'no chat created');
select is(pg_temp.dispatch(3, 3), null::jsonb, 'retrying a cancelled dispatch cannot start it');

select pg_temp.edit(4, '{"title":"Explicit cancellation","done":0}');
select is(pg_temp.dispatch(4, 4, cancel => true), null::jsonb, 'persist cancellation even before creation');
select is(pg_temp.dispatch(4, 4), null::jsonb, 'an abandoned request cannot later be created');
select isnt(pg_temp.dispatch(4, 5), null::jsonb, 'a deliberate later assignment has its own identity');
select is(pg_temp.dispatch(4, 5, cancel => true, remove => true), null::jsonb, 'cancel after a lost acceptance');
select is((select count(*) from public.chats where id = pg_temp.chat(5)), 0::bigint, 'remove a chat created during cancellation');
select is(pg_temp.field(4, 'agent_state'), null, 'a cancelled queued dispatch does not leave a waiting badge');

select pg_temp.edit(5, '{"title":"Already completed","done":1,"completed_at":400}');
select public.sync_push('[{"tbl":"completions","uuid":"40000000-0000-4000-8000-000000000001",
  "updated_at":1000,"data":{"task_uuid":"10000000-0000-4000-8000-000000000005","done_at":400}}]');
select isnt(pg_temp.dispatch(5, 6, 400, null, 'undo-observed'), null::jsonb, 'reopen a deliberately selected completed task');
select is(pg_temp.field(5, 'done'), '0', 'reopen before agent work');
select ok((select deleted from public.sync_rows where tbl = 'completions'),
  'remove only the selected Done entry in the same transaction');
select isnt(pg_temp.dispatch(5, 7, null, 'undo-observed'), null::jsonb, 'assign it again deliberately');
select is(pg_temp.claim(6), null::jsonb, 'the superseded chat does not start');
select ok(pg_temp.report(7, 6, 'failed', 'A start failed'), 'an unsuccessful attempt can report its reason');
select ok(pg_temp.report(7, 7, 'working'), 'a deliberate retry can go back to work');
select ok(pg_temp.report(7, 6, 'failed', 'A start failed'), 'a prior acknowledgement survives another report');
select is(pg_temp.field(5, 'notes'), 'A start failed', 'an old receipt does not append another failure');
select is(pg_temp.field(5, 'agent_state'), 'working', 'an old receipt does not overwrite newer progress');

select pg_temp.edit(6, '{"title":"Scheduled task","due_at":"2026-12-18","done":0}');
select isnt(pg_temp.dispatch(6, 8), null::jsonb, 'queue a chat against the initial due date');
create temp table old_due as select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(6);
select pg_temp.edit(6, '{"due_at":"2027-01-18","notes":"Latest notes"}');
select is(pg_temp.claim(8, (select seq from old_due)), null::jsonb,
  'a claim based on the old due date keeps waiting');
select is((select state from public.chats where id = pg_temp.chat(8)), 'waiting',
  'the rescheduled chat remains queued');
select is(pg_temp.claim(8, (select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(6))) -> 'handoff_task' ->> 'notes',
  'Latest notes', 'a valid claim includes the task snapshot it checked');
select is(pg_temp.claim(8, (select seq from old_due)), null::jsonb,
  'an older claim cannot repeat the start');


-- The shipped app inserts the chat first and updates the task through sync.
select pg_temp.edit(7, '{"title":"Reassigned","notes":"Original","done":0,"due_at":"2026-12-18"}');
select isnt(pg_temp.dispatch(7, 9), null::jsonb, 'queue the managed assignment');
insert into public.chats (id, task_uuid, worker_id, agent, mode, state, preface)
values (pg_temp.chat(10), pg_temp.task(7),
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'claude', 'chat', 'waiting', 'Legacy opening');
select pg_temp.edit(7, '{"agent":"Claude","agent_state":"waiting"}');
select is(pg_temp.claim(9), null::jsonb, 'legacy assignment supersedes a queued managed claim');
select is((select state from public.chats where id = pg_temp.chat(9)), 'ended',
  'show why the stale chat did not start');
create temp table legacy_due as select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(7);
select pg_temp.edit(7, '{"due_at":"2027-01-18"}');
select is(pg_temp.claim(10, (select seq from legacy_due), 'chat'), null::jsonb,
  'a rescheduled legacy chat refuses the worker’s old due snapshot');
select is((select state from public.chats where id = pg_temp.chat(10)), 'waiting',
  'a stale legacy claim keeps the chat waiting');
select is(pg_temp.claim(10, (select seq from public.sync_rows
  where tbl = 'tasks' and uuid = pg_temp.task(7)), 'chat') ->> 'state', 'running',
  'a current legacy due snapshot still claims normally');
select ok(pg_temp.report(10, 8, 'review', 'Legacy answer'),
  'a current legacy chat writes its answer in the report transaction');
select ok(pg_temp.report(10, 8, 'review', 'Legacy answer'), 'legacy answer receipt replays safely');
select is(pg_temp.field(7, 'notes'), E'Original\n\nLegacy answer', 'legacy replay appends only once');
select is(pg_temp.field(7, 'agent_state'), 'review', 'legacy answer sets review');

select pg_temp.edit(8, '{"title":"Already running","notes":"Edited from phone","done":0}');
select pg_temp.dispatch(8, 11);
select pg_temp.claim(11);
insert into public.chats (id, task_uuid, worker_id, agent, mode, state, preface)
values (pg_temp.chat(12), pg_temp.task(8),
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'claude', 'chat', 'waiting', 'Legacy opening');
select pg_temp.edit(8, '{"agent":"Claude","agent_state":"working"}');
select ok(pg_temp.report(11, 9, 'review', 'Stale answer'), 'settle a superseded answer');
select is(pg_temp.field(8, 'notes'), 'Edited from phone', 'the stale answer cannot append notes');
select is(pg_temp.field(8, 'agent_state'), 'working', 'the stale answer cannot replace the legacy assignment status');

-- Exercise both sides of the old check-then-write gap.
select pg_temp.edit(9, '{"title":"Legacy race","notes":"Original","done":0}');
insert into public.chats (id, task_uuid, worker_id, agent, mode, state, preface)
values (pg_temp.chat(13), pg_temp.task(9),
  'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'claude', 'chat', 'new', 'Legacy opening');
select ok(pg_temp.report(13, 10, 'working'), 'the incumbent finishes writing before a replacement');
select is(pg_temp.field(9, 'agent_state'), 'working', 'the incumbent RPC has already written');
select pg_temp.dispatch(9, 14);
select ok(pg_temp.report(13, 11, 'review', 'Late legacy answer'), 'settle a report after reassignment');
select is(pg_temp.field(9, 'notes'), 'Original', 'stale legacy report cannot append its answer');
select is(pg_temp.field(9, 'agent_state'), 'waiting', 'stale legacy report cannot overwrite status');

-- Scoped access verified chat mode before the user switched it.
select pg_temp.edit(10, '{"title":"Switch mode","done":0}');
select is(pg_temp.dispatch(10, 15) ->> 'mode', 'chat', 'assignment started in verified mode');
update public.chats set mode = 'terminal' where id = pg_temp.chat(15);
select is(pg_temp.claim(15, mode => 'chat'), null::jsonb, 'stale mode cannot claim a task chat');
select is((select state from public.chats where id = pg_temp.chat(15)), 'waiting',
  'a mode mismatch leaves the opening queued');
select is(pg_temp.claim(15, mode => 'terminal') ->> 'state', 'running',
  'a fresh verification can claim the new mode');

insert into public.workers (id, name) values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'Another worker');
select pg_temp.edit(11, '{"title":"Owned task","notes":"Original","done":0}');
select isnt(pg_temp.dispatch(11, 16), null::jsonb, 'assign the owner’s task');
select is(public.claim_task_chat(
  pg_temp.chat(16), 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'waiting'
), null::jsonb, 'another worker on the same account cannot claim this assignment');
select ok(public.report_task_chat(
  pg_temp.chat(16), 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
  '30000000-0000-4000-8000-000000000012', 'review', 'Wrong worker'
), 'the server settles an obsolete report for a different worker');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(pg_temp.claim(16), null::jsonb, 'another account cannot claim with the assigned worker ID');
select ok(pg_temp.report(16, 12, 'review', 'Wrong account'),
  'a report from another account settles without acknowledging work');
select pg_temp.edit(11, '{"title":"Different task with the same UUID","done":0}');
select throws_ok($$select pg_temp.dispatch(11, 17)$$,
  '22023', 'worker is unavailable', 'an assignment can only use its owner’s worker');
select is(pg_temp.field(11, 'agent_state'), null, 'the refused assignment leaves that task untouched');

set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
select is((select state from public.chats where id = pg_temp.chat(16)), 'waiting',
  'other workers and accounts leave the opening queued');
select is(pg_temp.field(11, 'notes'), 'Original', 'only the assigned worker can add notes');
select is(pg_temp.claim(16) ->> 'state', 'running', 'the assigned worker can still claim');
select ok(pg_temp.report(16, 12, 'review', 'Correct answer'),
  'unrelated requests do not reserve the assigned worker’s report receipt');
select is(pg_temp.field(11, 'notes'), E'Original\n\nCorrect answer',
  'the owner sees only the assigned worker’s answer');

select * from finish();
rollback;
