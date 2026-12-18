begin;
select plan(19);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'runtime@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'other@caldo.invalid');

insert into public.workers (id, user_id, name) values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', '11111111-1111-4111-8111-111111111111', 'Desk'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', '11111111-1111-4111-8111-111111111111', 'Laptop');

insert into public.chats (id, user_id, worker_id, agent, mode, state, prompt) values
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc1', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'codex', 'chat', 'running', ''),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc2', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', 'codex', 'chat', 'running', ''),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc3', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'shell', 'terminal', 'running', '');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', case when who is null then 'anon' else 'authenticated' end, true),
    set_config('request.jwt.claims', case when who is null then '{"role":"anon"}'
      else json_build_object('sub', who, 'role', 'authenticated')::text end, true);
$$;
create function pg_temp.worker() returns uuid language sql immutable as $$
  select 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid;
$$;
create function pg_temp.chat() returns uuid language sql immutable as $$
  select 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1'::uuid;
$$;
create function pg_temp.token() returns text language sql stable as $$
  select current_setting('caldo.runtime_test_token');
$$;

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select throws_ok($$ select public.issue_worker_runtime_credential(pg_temp.worker()) $$,
  '42501', 'Worker is not owned by this account', 'only owner can enroll');
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
insert into public.chat_items (chat_id, id, seq, kind, body)
  values (pg_temp.chat(), 'u-open', 6, 'user', '{"text":"legacy opening"}');

do $$ begin
  perform set_config('caldo.runtime_test_token', public.issue_worker_runtime_credential(pg_temp.worker()), true);
end $$;
select ok(pg_temp.token() ~ '^[0-9a-f]{64}$', 'owner enrollment returns a worker credential');
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'msg_text:0', 'reply') $$,
  '42501', 'permission denied for function scoped_worker_save_reply', 'the account route cannot use the scoped writer');

select pg_temp.act_as(null);
select throws_ok($$ select public.issue_worker_runtime_credential(pg_temp.worker()) $$,
  '42501', 'permission denied for function issue_worker_runtime_credential', 'anonymous callers cannot enroll');
select is(public.scoped_worker_heartbeat(pg_temp.token()), pg_temp.worker(),
  'the enrolled credential uses the existing heartbeat');
select is((select state from public.scoped_worker_chat(pg_temp.token(), pg_temp.chat())), 'running',
  'the enrolled credential uses the existing status read');
select is(public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'msg_text:0', 'reply'), 7, 'the server assigns the position after existing rows');
select is(public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'msg_text:0', 'reply'), 7, 'retry keeps the original sequence');
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'msg_text:0', 'different text') $$,
  '23505', 'This reply ID was already used', 'a finalized ID is immutable');
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'u-open', 'reply') $$,
  '22023', 'Invalid transcript reply', 'user input IDs are reserved');
select hasnt_function('public', 'scoped_worker_save_reply',
  array['text', 'uuid', 'text', 'integer', 'text'], 'the scoped caller controls no sequence');
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), 'cccccccc-cccc-4ccc-8ccc-ccccccccccc2', 'msg_text:0', 'reply') $$,
  '42501', 'Chat is not assigned to this worker', 'sibling worker is outside the assignment');
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), 'cccccccc-cccc-4ccc-8ccc-ccccccccccc3', 'msg_text:0', 'reply') $$,
  '42501', 'Chat is not assigned to this worker', 'terminal persistence is outside the scope');
select is(public.scoped_worker_post_text(pg_temp.token(), pg_temp.chat(),
    'dddddddd-dddd-4ddd-8ddd-ddddddddddd1', 'existing API reply'), 8,
  'the prior scoped reply API remains available');

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
insert into public.chat_items (chat_id, id, seq, kind) values
  (pg_temp.chat(), 'u-next', 7, 'user'),
  (pg_temp.chat(), 'tool-next', 7, 'tool');
insert into public.chat_items (chat_id, id, seq, kind, body)
  values (pg_temp.chat(), 'tool-next', 11, 'tool', '{"done":true}')
  on conflict (chat_id, id) do update set seq = excluded.seq, body = excluded.body;
select is((select body from public.chat_items where chat_id = pg_temp.chat() and id = 'tool-next'),
  '{"done":true}'::jsonb, 'an account upsert can still revise an existing item');

select results_eq($$ select id, seq, kind from public.chat_items where chat_id = pg_temp.chat() order by seq $$,
  $$ values ('u-open'::text, 6, 'user'::text),
            ('msg_text:0', 7, 'text'),
            ('scoped:dddddddd-dddd-4ddd-8ddd-ddddddddddd1', 8, 'text'),
            ('u-next', 9, 'user'),
            ('tool-next', 10, 'tool') $$,
  'legacy and scoped writes share the ordered transcript with no duplicate reply');
select ok(public.revoke_worker_credential(pg_temp.worker()), 'owner can revoke the credential');
select pg_temp.act_as(null);
select throws_ok($$ select public.scoped_worker_save_reply(
    pg_temp.token(), pg_temp.chat(), 'msg_text:0', 'reply') $$,
  '28000', 'Invalid worker credential', 'revocation blocks retries');
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select lives_ok($$ insert into public.chat_items (chat_id, id, seq, kind)
  values (pg_temp.chat(), 'n-note', 11, 'note') $$, 'the legacy account path still works');

select * from finish();
rollback;
