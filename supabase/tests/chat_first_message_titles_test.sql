begin;
select plan(6);

insert into auth.users (id, email)
  values ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid');

set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
insert into public.chats (id, agent, mode, state, title)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'idle', 'Manual');

insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 0, 'text', '{"text":"Answer"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'event', 1, 'user', '{"text":"Event","sender":{"event":"pull"}}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'photo', 2, 'user', '{"text":"  "}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'ulimit1', 3, 'user', '{"text":"Please carry on"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'edit', 4, 'user', '{"text":"Edited","edit":"u5"}');
select is((select first_message_excerpt from public.chats), null::text,
  'only text from a regular message supplies the title');

insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u7', 7, 'user', '{"text":"Later message"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u6', 6, 'user', '{"text":"  The first saved\n message  " }');
select is((select first_message_excerpt from public.chats), 'The first saved message',
  'a batch takes the earliest message and folds whitespace');
select is((select title from public.chats), 'Manual',
  'recording the excerpt preserves the manual title');

insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u5', 5, 'user', '{"text":"Sent before the batch"}');
select is((select first_message_excerpt from public.chats), 'Sent before the batch',
  'an earlier message can reach the database after a later one');

update public.chats set title = '';
insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u8', 8, 'user', '{"text":"Newest message"}');
select results_eq($$select title, first_message_excerpt from public.chats$$,
  $$values (''::text, 'Sent before the batch'::text)$$,
  'clearing a custom title leaves the original excerpt available');

insert into public.chats (id, agent, mode, state)
  values ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'codex', 'chat', 'idle');
insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'first', 0, 'user',
          jsonb_build_object('text', repeat('word ', 1000)));
select is((select length(first_message_excerpt) from public.chats
  where id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'), 240,
  'the chat list only needs a bounded excerpt');

select * from finish();
rollback;
