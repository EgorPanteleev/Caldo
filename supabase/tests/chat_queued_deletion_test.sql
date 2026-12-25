begin;
select plan(14);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

insert into public.chats (id, agent, mode, state, prompt, files, updated_at) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'waiting',
   'Opening', '[{"key":"file","width":130}]', '2026-01-01Z');
insert into public.chat_in (chat_id, kind, key, data, files) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'a', 'First', null),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'b', E'Next\n  line', null),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'c', '', '[{"key":"pic"}]');
update public.chat_in set edit_version = 1 where key = 'a';

select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', null,
  '[{"key":"c","data":"","version":0},{"key":"a","data":"First","version":0}]', '{}')$$,
  '22023', null, 'a stale edit version rejects the selection');
select is((select count(*) from public.chat_in), 3::bigint, 'nothing was removed');
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', '{"prompt":"Opening","keys":[]}', '[]', '{}')$$,
  '22023', null, 'opening files changed');
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', '{"prompt":"Before","keys":["file"]}', '[]', '{}')$$,
  '22023', null, 'opening text changed');
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', null,
  '[{"key":"a","data":"First","version":1}]', '{}')$$,
  '22023', null, 'another account cannot withdraw messages');
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

select is(public.delete_queued_messages('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  '{"prompt":"Opening","keys":["file"]}',
  '[{"key":"a","data":"First","version":1},{"key":"c","data":"","version":0}]', '{}'),
  '{"prompt":"","preface":null,"first_message_excerpt":"Next line"}'::jsonb,
  'a mixed selection promotes the next queued title');
select results_eq($$select prompt, files, state, updated_at from public.chats$$,
  $$values (''::text, null::jsonb, 'waiting'::text, '2026-01-01Z'::timestamptz)$$,
  'clear the opening without starting the chat or reporting activity');
select results_eq($$select key from public.chat_in$$, $$values ('b'::text)$$,
  'only the unselected line can reach the worker');
update public.chat_in set delivery_started = true;
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', null,
  '[{"key":"b","data":"Next\n  line","version":0}]', '{}')$$,
  '22023', null, 'handoff already began');
update public.chat_in set delivery_started = false;
update public.chats set state = 'running';
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', null,
  '[{"key":"b","data":"Next\n  line","version":0}]', '{}')$$,
  '22023', null, 'worker claim wins');

update public.chats set state = 'new', prompt = E'Do this\n\nTask', preface = 'Do this';
select is(public.delete_queued_messages('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  '{"prompt":"Do this\n\nTask","preface":"Do this","keys":[]}', '[]', '{}')->>'prompt',
  'Task', 'deleting task instructions preserves the task');
select throws_ok($$select public.delete_queued_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', '{"prompt":"Task","preface":"","keys":[]}', '[]', '{}')$$,
  '22023', null, 'task details alone cannot be withdrawn');
insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 1, 'text', '{"text":"Answer"}');
select is(public.delete_queued_messages('dddddddd-dddd-4ddd-8ddd-dddddddddddd', null,
  '[{"key":"b","data":"Next\n  line","version":0}]', array['reply'])->>'first_message_excerpt',
  null::text, 'deleting the last line clears the excerpt');
select is((select body from public.chat_items), '{"deleted":true}'::jsonb,
  'confirmed rows in the selection keep their transcript positions');
select * from finish();
rollback;
