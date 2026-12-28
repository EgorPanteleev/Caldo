begin;
select plan(24);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

create function pg_temp.id(i int) returns uuid language sql immutable as $$
  select ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb' || i)::uuid;
$$;
insert into public.agent_projects (id, name, colour, sources, instructions, context)
  values (pg_temp.id(9), 'Work', 'blue', '["folder:Notes"]', 'Ask first', 'Latest');
insert into public.chats (id, agent, state, dir, workspace, session, notes, context)
  values (pg_temp.id(1), 'claude', 'running', '/here', '{"root":"/here"}', 'session', 'kept', 'mine');
insert into public.chats (id, parent_id, agent, state) values
  (pg_temp.id(2), pg_temp.id(1), 'codex', 'waiting'),
  (pg_temp.id(3), pg_temp.id(1), 'codex', 'ended'),
  (pg_temp.id(4), pg_temp.id(2), 'codex', 'idle'),
  (pg_temp.id(5), null, 'claude', 'idle');

select throws_ok($$ select public.set_chat_project(pg_temp.id(1), pg_temp.id(9), '[]') $$,
  '22023', 'Project unavailable or folders changed', 'stale folder setup cannot move chats');
select is_empty('select * from public.chat_in', 'nothing queued on failure');

select is(public.set_chat_project(pg_temp.id(4), pg_temp.id(9), '["folder:Notes"]'),
  jsonb_build_object('ids', array[pg_temp.id(1), pg_temp.id(2), pg_temp.id(3), pg_temp.id(4)],
    'name', 'Work', 'colour', 'blue'), 'a nested chat moves its root and siblings too');
select is((select count(*) from public.chats where project_id = pg_temp.id(9) and project is null),
  4::bigint, 'all family members reference the project without a copy');
select ok((select project_id is null and project is null from public.chats where id = pg_temp.id(5)),
  'unrelated chat stays put');
select ok((select dir = '/here' and workspace = '{"root":"/here"}' and session = 'session'
  and notes = 'kept' and context = 'mine' and state = 'running' from public.chats where id = pg_temp.id(1)),
  'session, files and own context stay put');
select results_eq('select chat_id, kind from public.chat_in order by chat_id',
  $$ values (pg_temp.id(1), 'settings'::text), (pg_temp.id(4), 'settings'::text) $$,
  'refresh active programs only');
select public.set_chat_project(pg_temp.id(1), pg_temp.id(9), '["folder:Notes"]');
select is((select count(*) from public.chat_in), 2::bigint, 'retry does not restart twice');
insert into public.chats (id, parent_id, agent) values (pg_temp.id(6), pg_temp.id(4), 'codex');
select is((select project_id from public.chats where id = pg_temp.id(6)), pg_temp.id(9),
  'late subchat inherits its parent’s new project');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
insert into public.chats (id, agent) values (pg_temp.id(7), 'codex');
select throws_ok($$ select public.set_chat_project(pg_temp.id(2), null, null) $$,
  '22023', 'Chat unavailable', 'another owner cannot move the family');
select throws_ok($$ select public.set_chat_project(pg_temp.id(7), pg_temp.id(9), '["folder:Notes"]') $$,
  '22023', 'Project unavailable or folders changed', 'another owner cannot read the destination');

set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
delete from public.agent_projects where id = pg_temp.id(9);
select is((select count(distinct project_archive_id) from public.chats), 1::bigint,
  'a deleted project has one shared archive');
select is((select count(*) from public.chats where project_archive_id is not null and
  project_id is null and project = '{"name":"Work","colour":"blue"}'), 5::bigint,
  'all five keep just the label and archive reference');
select is((select snapshot->'context'->0->>'body' from public.agent_project_archives), 'Latest',
  'the archive has the final shared info');
select is((select snapshot->>'instructions' from public.agent_project_archives), 'Ask first',
  'the user instructions survive deletion');
select ok((select snapshot->>'source_project_id' = pg_temp.id(9)::text
  and snapshot->'sources' = '["folder:Notes"]'::jsonb from public.agent_project_archives),
  'a waiting chat can resolve its original worker folders');
insert into public.chats (id, parent_id, agent) values (pg_temp.id(8), pg_temp.id(4), 'codex');
select is((select project_archive_id from public.chats where id = pg_temp.id(8)),
  (select id from public.agent_project_archives), 'a later subchat inherits the same archive');
set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is_empty('select * from public.agent_project_archives', 'other owners cannot read retired projects');
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
select throws_ok($$update public.agent_project_archives set snapshot = '{}'$$,
  '42501', 'permission denied for table agent_project_archives', 'archives are read only');
select is(public.set_chat_project(pg_temp.id(1), null, null)->'name', 'null'::jsonb, 'clear the project');
select is_empty('select * from public.chats where project_id is not null or project is not null',
  'clears snapshots for the whole family');
select is_empty('select * from public.agent_project_archives', 'last unassignment releases the archive');
insert into public.agent_projects (id, name) values (pg_temp.id(9), 'Again');
select public.set_chat_project(pg_temp.id(1), pg_temp.id(9), '[]');
delete from public.agent_projects where id = pg_temp.id(9);
delete from public.chats where id = pg_temp.id(8);
select is((select count(*) from public.agent_project_archives), 1::bigint,
  'removing one chat keeps its siblings’ fallback');
delete from public.chats where id = pg_temp.id(1);
select is_empty('select * from public.agent_project_archives', 'cascading chat deletion releases the final reference');
select * from finish();
rollback;
