begin;
select plan(10);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
insert into public.workers (id, name)
  values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'Desk');
insert into public.chats (id, worker_id, agent, mode, state)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
          'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'codex', 'chat', 'idle');
insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 0, 'text', '{"text":"Answer"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'tool', 1, 'tool', '{}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u1', 2, 'user', '{"text":"Question"}');
update public.chats set updated_at = '2026-12-19 10:00+00';

select results_eq($$select reaction, reaction_version from public.chat_items
  where id = 'reply'$$, $$values (null::text, 0)$$, 'messages start without a reaction');

update public.chat_items set reaction = '👍' where id = 'reply';
select results_eq($$select reaction, reaction_version, body from public.chat_items
  where id = 'reply'$$, $$values ('👍'::text, 1, '{"text":"Answer"}'::jsonb)$$,
  'setting a reaction leaves the message intact');
select is((select updated_at from public.chats), '2026-12-19 10:00+00'::timestamptz,
  'reacting does not mark the chat as having new messages');

insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 0, 'text', '{"text":"Edited"}')
  on conflict (chat_id, id) do update set body = excluded.body;
select results_eq($$select reaction, reaction_version, body from public.chat_items
  where id = 'reply'$$, $$values ('👍'::text, 1, '{"text":"Edited"}'::jsonb)$$,
  'a legacy worker rewrite keeps the reaction');

update public.chat_items set reaction = '❤️' where id = 'reply';
select results_eq($$select reaction, reaction_version from public.chat_items
  where id = 'reply'$$, $$values ('❤️'::text, 2)$$, 'another emoji replaces the reaction');
update public.chat_items set reaction = null where id = 'reply';
select results_eq($$select reaction, reaction_version from public.chat_items
  where id = 'reply'$$, $$values (null::text, 3)$$, 'removing a reaction advances its version');
update public.chat_items set reaction = '🎉' where id = 'u1';
select is((select reaction from public.chat_items where id = 'u1'), '🎉',
  'outgoing messages can also receive reactions');
select throws_ok($$update public.chat_items set reaction = 'text' where id = 'reply'$$,
  '23514', null, 'the database checks the emoji');
select throws_ok($$update public.chat_items set reaction = '👍' where id = 'tool'$$,
  '23514', null, 'tool rows cannot receive reactions');

set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is_empty($$update public.chat_items set reaction = '👎' returning reaction$$,
  'another account cannot react to these messages');

select * from finish();
rollback;
