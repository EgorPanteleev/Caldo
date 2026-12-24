begin;
select plan(10);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

insert into public.chats (id, agent, mode, state, updated_at) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'waiting', '2026-01-01Z');
insert into public.chat_in (chat_id, kind, key, data, files) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'a', 'First', '[{"name":"a.png"}]'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'b', 'Second', null);
create temporary table original as select id, created_at, delivery_order, files from public.chat_in;
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'a', 'First', 0, E'New\n  caption'), '{"edit_version":1,"excerpt":"New caption"}'::jsonb,
  'editing the first message refreshes its automatic title');
select results_eq($$select state, updated_at, first_message_excerpt from public.chats$$,
  $$values ('waiting'::text, '2026-01-01Z'::timestamptz, 'New caption'::text)$$,
  'no Start or activity change');
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'a', 'First', 0, 'Stale'), null::jsonb, 'stale text cannot overwrite an edit');
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'b', 'Second', 0, '  '), null::jsonb, 'reject blank edits');
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'b', 'Second', 0, 'Later'), '{"edit_version":1,"excerpt":null}'::jsonb,
  'a later edit leaves the title alone');
select results_eq($$select id, created_at, delivery_order, files from public.chat_in order by id$$,
  $$select * from original order by id$$, 'same rows, order, files and times');
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'b', 'Later', 1, 'Other'), null::jsonb, 'another account cannot edit');
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
update public.chat_in set delivery_started = true where key = 'b';
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'b', 'Later', 1, 'Claimed'), null::jsonb, 'delivery already began');
update public.chats set state = 'running';
select is(public.edit_queued_message('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'a', E'New\n  caption', 1, 'Too late'), null::jsonb, 'worker claim wins');
select results_eq($$select data from public.chat_in order by delivery_order$$,
  $$values (E'New\n  caption'::text), ('Later'::text)$$, 'only the revised words reach the worker');
select * from finish();
rollback;
