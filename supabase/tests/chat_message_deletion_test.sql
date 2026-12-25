begin;
select plan(11);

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
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u1', 1, 'user', '{"text":"First"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'tool', 2, 'tool', '{}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 3, 'text', '{"text":"Answer","files":[{}]}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'u2', 4, 'user', '{"text":"Next"}');
update public.chat_items set reaction = '👍' where id = 'reply';

select throws_ok($$select public.delete_chat_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['u1','tool'])$$,
  '22023', null, 'unfinished tools prevent deletion');
select is((select kind from public.chat_items where id = 'u1'), 'user', 'failure is atomic');

select public.delete_chat_messages('dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['u1','reply']);
select results_eq($$select seq, kind, body, reaction from public.chat_items
  where id in ('u1','reply') order by seq$$,
  $$values (1,'note'::text,'{"deleted":true}'::jsonb,null::text),
           (3,'note','{"deleted":true}',null)$$, 'only positions remain');
select is((select first_message_excerpt from public.chats), 'Next', 'refresh the automatic title');
select lives_ok($$select public.delete_chat_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['u1','reply'])$$, 'safe to retry');
insert into public.chat_items (chat_id, id, seq, kind, body)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 9, 'text', '{"text":"Replay"}')
  on conflict (chat_id, id) do update set kind = excluded.kind, body = excluded.body, seq = excluded.seq;
select results_eq($$select seq,kind,body from public.chat_items where id = 'reply'$$,
  $$values (3,'note'::text,'{"deleted":true}'::jsonb)$$, 'worker replay cannot restore content');
select is((select body->>'text' from public.chat_items where id = 'u2'), 'Next', 'other messages remain');

insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'thought', 5, 'thinking', '{"text":"plan"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'read', 6, 'tool', '{"done":true}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'edit', 7, 'tool', '{"done":true,"failed":true}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'answer', 8, 'text', '{"text":"report"}'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'ask', 9, 'ask', '{}');
select throws_ok($$select public.delete_chat_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['read','ask'])$$,
  '22023', null, 'permission questions cannot be deleted');
select public.delete_chat_messages('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
  array['thought','read','edit','answer']);
select is((select count(*) from public.chat_items where seq between 5 and 8
  and kind = 'note' and body = '{"deleted":true}'), 4::bigint,
  'a whole run and a message leave only hidden positions');
select lives_ok($$select public.delete_chat_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['thought','read','edit','answer'])$$,
  'safe to retry a run');

set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select throws_ok($$select public.delete_chat_messages(
  'dddddddd-dddd-4ddd-8ddd-dddddddddddd', array['u2'])$$,
  '22023', null, 'another account cannot delete messages');

select * from finish();
rollback;
