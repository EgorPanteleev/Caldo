begin;
select plan(39);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

insert into public.workers (id, user_id, name, seen_at) values
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', '11111111-1111-4111-8111-111111111111', 'Desk', '2020-01-01 UTC'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', '11111111-1111-4111-8111-111111111111', 'Laptop', '2020-01-01 UTC'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb3', '22222222-2222-4222-8222-222222222222', 'Other account', '2020-01-01 UTC');

insert into public.chats (id, user_id, worker_id, agent, mode, state, prompt) values
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc1', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'codex', 'chat', 'running', 'Account context'),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc2', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2', 'codex', 'chat', 'running', 'Laptop context'),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc3', '22222222-2222-4222-8222-222222222222',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'codex', 'chat', 'running', 'Foreign context'),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc4', '11111111-1111-4111-8111-111111111111',
    null, 'codex', 'chat', 'waiting', 'Unassigned context'),
  ('cccccccc-cccc-4ccc-8ccc-ccccccccccc5', '11111111-1111-4111-8111-111111111111',
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1', 'shell', 'terminal', 'running', '');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', case when who is null then 'anon' else 'authenticated' end, true),
    set_config('request.jwt.claims', case when who is null then '{"role":"anon"}'
      else json_build_object('sub', who, 'role', 'authenticated')::text end, true);
$$;
create function pg_temp.desk() returns uuid language sql immutable as $$
  select 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb1'::uuid;
$$;
create function pg_temp.chat() returns uuid language sql immutable as $$
  select 'cccccccc-cccc-4ccc-8ccc-ccccccccccc1'::uuid;
$$;
create function pg_temp.reply() returns uuid language sql immutable as $$
  select 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1'::uuid;
$$;
create function pg_temp.token() returns text language sql stable as $$
  select current_setting('caldo.test_worker_token');
$$;

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select throws_ok($$ select public.issue_worker_credential(pg_temp.desk()) $$,
  '42501', 'Worker is not owned by this account', 'another account cannot issue the credential');
select throws_ok($$ select public.revoke_worker_credential(pg_temp.desk()) $$,
  '42501', 'Worker is not owned by this account', 'another account cannot revoke the credential');

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select lives_ok($$ insert into public.chat_in (chat_id, kind, data)
  values (pg_temp.chat(), 'line', 'legacy input') $$, 'a legacy app can enqueue input');
select lives_ok($$ insert into public.chat_items (chat_id, id, seq, kind, body)
  values (pg_temp.chat(), 'u-message', 4, 'user', '{"text":"legacy message"}') $$,
  'a legacy worker can write through the existing account policy');
select lives_ok($$ update public.workers set dirs = '["/tmp"]' where id = pg_temp.desk() $$,
  'legacy worker registration still uses the existing policy');

do $$ begin
  perform set_config('caldo.test_worker_token', public.issue_worker_credential(pg_temp.desk()), true);
end $$;
select ok(pg_temp.token() ~ '^[0-9a-f]{64}$', 'the credential is an opaque 256-bit value');
select throws_ok($$ select public.scoped_worker_heartbeat(pg_temp.token()) $$,
  '42501', 'permission denied for function scoped_worker_heartbeat',
  'the worker RPC belongs to the public API role');
select ok(not has_schema_privilege('authenticated', 'caldo_worker_access', 'USAGE'),
  'the account has no direct credential storage access');
select ok(not has_schema_privilege('anon', 'caldo_worker_access', 'USAGE'),
  'the public API role has no direct credential storage access');

reset role;
select ok((select token_hash = sha256(convert_to(pg_temp.token(), 'UTF8'))
  and octet_length(token_hash) = 32 from caldo_worker_access.credentials where worker_id = pg_temp.desk()),
  'only the token hash is stored');

select pg_temp.act_as(null);
select throws_ok($$ select public.issue_worker_credential(pg_temp.desk()) $$,
  '42501', 'permission denied for function issue_worker_credential', 'the public API cannot issue credentials');
select throws_ok($$ select public.revoke_worker_credential(pg_temp.desk()) $$,
  '42501', 'permission denied for function revoke_worker_credential', 'the public API cannot revoke credentials');
select throws_ok($$ select public.sync_pull(0, 1) $$,
  '42501', 'permission denied for function sync_pull', 'the public API cannot read account sync');
select throws_ok($$ select public.chat_inbox_open(pg_temp.desk(), pg_temp.reply()) $$,
  '42501', 'permission denied for function chat_inbox_open', 'the public API cannot use the legacy inbox');
select throws_ok($$ select public.scoped_worker_heartbeat(null) $$,
  '28000', 'Invalid worker credential', 'missing credentials are denied');
select throws_ok($$ select public.scoped_worker_heartbeat(repeat('0', 64)) $$,
  '28000', 'Invalid worker credential', 'unknown credentials are denied');
select is(public.scoped_worker_heartbeat(pg_temp.token()), pg_temp.desk(),
  'the credential can touch only its own worker, whose ID the server resolves');
select results_eq($$ select * from public.scoped_worker_chat(pg_temp.token(), pg_temp.chat()) $$,
  $$ select pg_temp.chat(), 'chat'::text, 'running'::text $$,
  'an assigned chat exposes only the narrow status shape');
select throws_ok($$ select public.scoped_worker_chat(pg_temp.token(), 'cccccccc-cccc-4ccc-8ccc-ccccccccccc2') $$,
  '42501', 'Chat is not assigned to this worker', 'same-account work assigned elsewhere is denied');
select throws_ok($$ select public.scoped_worker_chat(pg_temp.token(), 'cccccccc-cccc-4ccc-8ccc-ccccccccccc3') $$,
  '42501', 'Chat is not assigned to this worker', 'a foreign chat cannot use a worker ID to cross accounts');
select throws_ok($$ select public.scoped_worker_chat(pg_temp.token(), 'cccccccc-cccc-4ccc-8ccc-ccccccccccc4') $$,
  '42501', 'Chat is not assigned to this worker', 'unassigned work is denied');
select throws_ok($$ select public.scoped_worker_post_text(pg_temp.token(),
    'cccccccc-cccc-4ccc-8ccc-ccccccccccc2', pg_temp.reply(), 'unauthorized') $$,
  '42501', 'Chat is not assigned to this worker', 'a worker cannot post to a sibling chat');
select throws_ok($$ select public.scoped_worker_post_text(pg_temp.token(),
    'cccccccc-cccc-4ccc-8ccc-ccccccccccc3', pg_temp.reply(), 'unauthorized') $$,
  '42501', 'Chat is not assigned to this worker', 'a worker cannot post across accounts');
select throws_ok($$ select public.scoped_worker_post_text(pg_temp.token(),
    'cccccccc-cccc-4ccc-8ccc-ccccccccccc5', pg_temp.reply(), 'unauthorized') $$,
  '42501', 'Chat is not assigned to this worker', 'the text API cannot write to terminal transcripts');
select throws_ok($$ select public.scoped_worker_post_text(pg_temp.token(), pg_temp.chat(), pg_temp.reply(), '') $$,
  '22023', 'A reply needs an ID and between 1 and 262144 bytes', 'empty replies are refused');
select is(public.scoped_worker_post_text(pg_temp.token(), pg_temp.chat(), pg_temp.reply(), 'reply'),
  5, 'reply receives its sequence after existing messages');
select is(public.scoped_worker_post_text(pg_temp.token(), pg_temp.chat(), pg_temp.reply(), 'reply'),
  5, 'retrying a finalized reply returns the same sequence');
select throws_ok($$ select public.scoped_worker_post_text(pg_temp.token(), pg_temp.chat(), pg_temp.reply(), 'changed') $$,
  '23505', 'This reply ID was already used', 'a retry cannot overwrite a finalized reply');

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select ok((select seen_at > '2020-01-01 UTC'::timestamptz from public.workers where id = pg_temp.desk()),
  'the heartbeat updates the authenticated worker');
select is((select seen_at from public.workers where name = 'Laptop'), '2020-01-01 UTC'::timestamptz,
  'touching Desk leaves the other worker alone');
select results_eq($$ select kind, body from public.chat_items where chat_id = pg_temp.chat() order by seq $$,
  $$ values ('user'::text, '{"text":"legacy message"}'::jsonb), ('text', '{"text":"reply"}'::jsonb) $$,
  'the legacy app can read both the old item and one new finalized reply');
update public.chats set worker_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb2' where id = pg_temp.chat();
select pg_temp.act_as(null);
select throws_ok($$ select public.scoped_worker_chat(pg_temp.token(), pg_temp.chat()) $$,
  '42501', 'Chat is not assigned to this worker', 'reassigning a chat cuts off the prior worker');

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
do $$ begin
  perform set_config('caldo.test_rotated_worker_token', public.issue_worker_credential(pg_temp.desk()), true);
end $$;
select pg_temp.act_as(null);
select throws_ok($$ select public.scoped_worker_heartbeat(pg_temp.token()) $$,
  '28000', 'Invalid worker credential', 'rotation invalidates the first credential');
select is(public.scoped_worker_heartbeat(current_setting('caldo.test_rotated_worker_token')), pg_temp.desk(),
  'the rotated credential has the same narrow worker identity');
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select ok(public.revoke_worker_credential(pg_temp.desk()), 'the owner revokes the active credential');
select pg_temp.act_as(null);
select throws_ok($$ select public.scoped_worker_heartbeat(current_setting('caldo.test_rotated_worker_token')) $$,
  '28000', 'Invalid worker credential', 'revocation blocks later calls');
select throws_ok($$ select public.scoped_worker_chat(current_setting('caldo.test_rotated_worker_token'), pg_temp.chat()) $$,
  '28000', 'Invalid worker credential', 'revocation also blocks status reads');
select throws_ok($$ select public.scoped_worker_post_text(
    current_setting('caldo.test_rotated_worker_token'), pg_temp.chat(), pg_temp.reply(), 'reply') $$,
  '28000', 'Invalid worker credential', 'revocation also blocks reply retries');

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
do $$ begin
  perform set_config('caldo.test_worker_token', public.issue_worker_credential(pg_temp.desk()), true);
end $$;
delete from public.workers where id = pg_temp.desk();
insert into public.workers (id, name) values (pg_temp.desk(), 'Desk again');
select pg_temp.act_as(null);
select throws_ok($$ select public.scoped_worker_heartbeat(pg_temp.token()) $$,
  '28000', 'Invalid worker credential', 'a re-registered worker needs a new credential');

select * from finish();
rollback;
