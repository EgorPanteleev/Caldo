begin;
select plan(8);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
insert into public.chats (id, agent, mode, state) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'waiting'),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'shell', 'terminal', 'running');
select ok(public.send_chat_line('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'one', 'First', null), 'first send commits');
select ok(not public.send_chat_line('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'one', 'First', null), 'retry gets the original receipt');
select ok(public.send_chat_line('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'two', 'Second', '[{"name":"photo"}]'), 'a subsequent line can include files');
select results_eq($$select kind, data, files from public.chat_in order by delivery_order$$,
  $$values ('line'::text, 'First'::text, null::jsonb), ('line', 'Second', '[{"name":"photo"}]')$$,
  'only messages reach the inbox, in order');
select results_eq($$select state, first_message_excerpt from public.chats where mode = 'chat'$$,
  $$values ('waiting'::text, 'First'::text)$$, 'title updates without starting');
delete from public.chat_in;
select ok(not public.send_chat_line('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'one', 'First', null), 'retry after consumption cannot reinsert');
select throws_ok($$select public.send_chat_line('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
  'three', 'command', null)$$, '22023', null, 'never replay into a shell');
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select throws_ok($$select public.send_chat_line('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  'three', 'other', null)$$, '22023', null, 'only the owner can submit');
select * from finish();
rollback;
