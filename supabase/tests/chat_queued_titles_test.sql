begin;
select plan(6);

insert into auth.users (id, email)
  values ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

insert into public.chats (id, agent, mode, state, updated_at)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'waiting', '2026-01-01Z');

insert into public.chat_in (chat_id, kind, key, data, sender) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'edit', 'edit', 'Correction', null),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'event', 'Event', '{"event":"pull"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'limit1', 'Carry on', null),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'photo', E' \n ', null);
select is((select first_message_excerpt from public.chats), null::text,
  'commands, notifications, continuations and files without text do not name a chat');

insert into public.chat_in (chat_id, kind, data) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', E'  My first\n  message  '),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'Also in the batch');
select results_eq(
  $$select title, first_message_excerpt, first_message_seq, state, updated_at from public.chats$$,
  $$values (''::text, 'My first message'::text, null::integer, 'waiting'::text, '2026-01-01Z'::timestamptz)$$,
  'the automatic title is available before Start without reporting worker activity');

insert into public.chat_in (chat_id, kind, data)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'A later message');
select is((select first_message_excerpt from public.chats), 'My first message',
  'another send cannot replace the first queued title');

insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u1', 1, 'user', '{"text":"First in history"}');
select results_eq($$select first_message_excerpt, first_message_seq from public.chats$$,
  $$values ('First in history'::text, 1)$$,
  'the recorded transcript takes precedence once it arrives');

insert into public.chats (id, agent, mode, state, title, prompt) values
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee', 'claude', 'chat', 'waiting', 'Manual', ''),
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee1', 'claude', 'chat', 'waiting', '', 'Opening'),
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee2', 'shell', 'terminal', 'idle', '', ''),
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeee3', 'claude', 'chat', 'idle', '', '');
insert into public.chat_in (chat_id, kind, data)
  select id, 'line', repeat('word ', 1000) from public.chats;
select is((select count(*) from public.chats where first_message_excerpt is null), 3::bigint,
  'named chats, opening prompts and terminal input are left alone');
select results_eq(
  $$select length(first_message_excerpt) from public.chats where first_message_excerpt is not null order by id$$,
  $$values (16), (240)$$,
  'a saved excerpt is preserved and new excerpts stay bounded');

select * from finish();
rollback;
