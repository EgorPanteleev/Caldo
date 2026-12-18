-- The v2.31.1 (ca15a69) app writes chat_in and reads chat_items.
-- Its worker consumes the inbox and upserts history by (chat_id, id).
-- Exercise those calls against the full current migration chain as a user.
begin;
select plan(6);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'compat-one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'compat-two@caldo.invalid');

set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

insert into public.workers (id, name, agents) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'compatibility fixture', '[{"id":"codex","talks":true}]');
insert into public.chats (id, worker_id, agent, mode, prompt) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'codex', 'chat', 'Say when ready.');

insert into public.chat_in (chat_id, kind, data, key) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'line', 'Ready?', 'prior-line');
select results_eq(
  $$select kind, data, key from public.chat_in order by id$$,
  $$values ('line'::text, 'Ready?'::text, 'prior-line'::text)$$,
  'the prior enqueue columns still feed the worker');

insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'message:0', 3, 'text', '{"text":"Ready."}')
  on conflict (chat_id, id) do update set body = excluded.body;
select results_eq(
  $$select id, seq, kind, body from public.chat_items order by seq$$,
  $$values ('message:0'::text, 3, 'text'::text, '{"text":"Ready."}'::jsonb)$$,
  'the prior history projection reads a stored reply');
select ok(
  (select at is not null from public.chat_items where id = 'message:0'),
  'an older writer can omit the timestamp that newer readers use');

update public.chats set state = 'finished'
  where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
select is(
  (select state from public.chats where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  'finished', 'the prior worker can publish turn completion');

delete from public.chat_in where key = 'prior-line';
select is_empty(
  $$select 1 from public.chat_in where key = 'prior-line'$$,
  'the prior worker can acknowledge a command');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is_empty(
  $$select id from public.chat_items where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$,
  'the prior history projection respects current account isolation');

select * from finish();
rollback;
