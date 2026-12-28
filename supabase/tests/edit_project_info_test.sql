begin;
select plan(19);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

create function pg_temp.id(i int) returns uuid language sql immutable as $$
  select ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb' || i)::uuid;
$$;
insert into public.agent_projects(id, name, instructions, context)
  values (pg_temp.id(1), 'App', 'Ask first', E'📚 Calendar\nTasks\naaa');
insert into public.chats(id, agent, project_id, project, notes, context)
  values (pg_temp.id(2), 'codex', pg_temp.id(1), '{"context":"legacy","instructions":"copy"}', 'kept', 'mine'),
         (pg_temp.id(3), 'codex', pg_temp.id(1), null, 'second', 'more');
select is_empty('select project from public.chats where project is not null', 'old and new writers share one project');
update public.chats set project = '{"context":"stale"}';
select is_empty('select project from public.chats where project is not null', 'an old update cannot restore a copy');
select is(public.edit_project_info(pg_temp.id(1),'Calendar','Days',pg_temp.id(2),null,true)->>'status',
  'saved', 'first chat edits one passage');
select is(public.edit_project_info(pg_temp.id(1),'Tasks','Work',pg_temp.id(3),null,true)->>'version',
  '3', 'second edit to different words still applies');
select is(public.edit_project_info(pg_temp.id(1),'Calendar','Month')->>'status',
  'missing', 'conflicting edit refused');
select is(public.edit_project_info(pg_temp.id(1),'aa','x')->>'status',
  'ambiguous', 'overlapping matches are ambiguous');
select is(public.edit_project_info(pg_temp.id(1),'Days','Days')->>'status',
  'unchanged', 'identical text does not bump the version');
select is(public.edit_project_info(pg_temp.id(1),null,'overwritten',null,1)->>'status',
  'stale', 'whole-document write needs the version read');
select throws_ok($$select public.edit_project_info(pg_temp.id(1),null,'blind')$$,
  '22023', 'Give the original passage or the version being replaced', 'no blind replacement');
select ok((select context = E'📚 Days\nWork\naaa' and version = 3 and instructions = 'Ask first'
  and changed_by = 'chat:' || pg_temp.id(3)::text from public.agent_projects), 'only info changed and writer recorded');
select is((select count(*) from public.agent_project_versions), 3::bigint, 'only real changes enter history');
select ok((select notes = 'kept' and context = 'mine' from public.chats where id = pg_temp.id(2)),
  'chat instructions and notes untouched');
select is(public.edit_project_info(pg_temp.id(1),'aaa','',null,3,false,'desk')->>'version',
  '4', 'a worker can delete a passage against its base');
select is(public.edit_project_info(pg_temp.id(1),null,'replaced',null,4)->>'version',
  '5', 'whole replacement accepted with matching version');
select public.set_chat_project(pg_temp.id(2),null,null);
select is(public.edit_project_info(pg_temp.id(1),'replaced','late',pg_temp.id(2),null,true)->>'status',
  'moved', 'a moved chat cannot apply its pending edit to the old project');
set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(public.edit_project_info(pg_temp.id(1),'replaced','stolen')->>'status',
  'stale', 'another owner cannot read or change the text');
select throws_ok($$insert into public.chats (id,agent,project_id) values (pg_temp.id(4),'codex',pg_temp.id(1))$$,
  '22023', 'Project unavailable', 'another owner cannot attach to the project');
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
select is((select context from public.agent_projects), 'replaced', 'rejected writes left the info intact');
reset role;
select function_privs_are('public','edit_project_info',
  array['uuid','text','text','uuid','integer','boolean','text'],'anon',array[]::text[],'anonymous edits forbidden');
select * from finish();
rollback;
