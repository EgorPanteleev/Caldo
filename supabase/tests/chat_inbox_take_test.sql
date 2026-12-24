begin;
select plan(21);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

create function pg_temp.worker() returns uuid language sql immutable as $$
  select 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid;
$$;
create function pg_temp.run() returns uuid language sql immutable as $$
  select 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid;
$$;
create function pg_temp.shell() returns uuid language sql immutable as $$
  select 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1'::uuid;
$$;
create function pg_temp.take(done bigint[] default '{}') returns jsonb language sql as $$
  select public.chat_inbox_take(pg_temp.worker(), pg_temp.run(),
    array[pg_temp.shell()], array[pg_temp.shell()], done);
$$;
create function pg_temp.command(text) returns bigint language sql stable as $$
  select id from public.chat_in where key = $1;
$$;

insert into public.workers (id, name) values (pg_temp.worker(), 'Desk');
insert into public.chats (id, worker_id, agent, state)
  values (pg_temp.shell(), pg_temp.worker(), 'shell', 'running');
select ok(public.chat_inbox_open(pg_temp.worker(), pg_temp.run()), 'the worker opens its inbox');

insert into public.chat_in (chat_id, kind, key, data) values
  (pg_temp.shell(), 'keys', 'a', 'hé'),
  (pg_temp.shell(), 'keys', 'b', E'\033[A'),
  (pg_temp.shell(), 'size', 'resize', null),
  (pg_temp.shell(), 'keys', 'c', 'c'),
  (pg_temp.shell(), 'keys', 'd', 'd'),
  (pg_temp.shell(), 'line', 'send', 'go');
select is(pg_temp.take() #>> '{commands,0,data}', E'hé\033[A', 'a control ends a contiguous run of keys');
select results_eq(
  $$ select data, delivery_started from public.chat_in order by delivery_order $$,
  $$ values (E'hé\033[A'::text,true), (null,false), ('c',false), ('d',false), ('go',false) $$,
  'the merged bytes and handoff survive a lost response');
select is(pg_temp.take() #>> '{commands,0,terminal_started}', 'false', 'no second permission to type');
select is(pg_temp.take() #>> '{commands,0,delivery_started}', 'true', 'the interrupted handoff is visible');
select is(pg_temp.take(array[pg_temp.command('a'), pg_temp.command('resize'), pg_temp.command('c')])
          #>> '{commands,0,key}', 'resize', 'acknowledge only started keys and claim the next control');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.run(), pg_temp.command('resize'), false, null),
  'the resize keeps its own acknowledgement');

update public.chat_in set delivery_retry_at = now() + interval '1 minute' where key = 'd';
select is(pg_temp.take() #>> '{commands,0,data}', 'c', 'a retry is never merged into an earlier command');
select is(pg_temp.take(array[pg_temp.command('c')])->'commands', '[]'::jsonb, 'the retry still blocks its chat');
update public.chat_in set delivery_retry_at = null where key = 'd';
select is(pg_temp.take() #>> '{commands,0,terminal_started}', 'true', 'live bytes are ready in the claim response');
update public.chat_in set files = '[{"key":"file"}]' where key = 'send';
select is(pg_temp.take(array[pg_temp.command('d')]) #>> '{commands,0,terminal_started}', 'false',
  'a line with files still waits for preparation');
select ok(public.chat_inbox_begin(pg_temp.worker(), pg_temp.run(), pg_temp.command('send')),
  'a full line uses the usual handoff');
select is(pg_temp.take(array[pg_temp.command('send')]) #>> '{commands,0,key}', 'send',
  'the keys acknowledgement cannot remove a started line');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.run(), pg_temp.command('send'), false, null),
  'the line can be settled');

insert into public.chat_in (chat_id, kind, key, data) values
  (pg_temp.shell(), 'line', 'plain', 'ls');
select is(pg_temp.take() #>> '{commands,0,terminal_started}', 'true',
  'a terminal line without attachments can go immediately');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.run(), pg_temp.command('plain'), false, null),
  'the plain line is acknowledged separately');

insert into public.chat_later (chat_id, key, data, send_at) values
  (pg_temp.shell(), 'due', 'now', now()), (pg_temp.shell(), 'later', 'later', now() + interval '1 hour');
select is(pg_temp.take() #>> '{commands,0,key}', 'due', 'the same call promotes and claims due bookings');
select is((pg_temp.take()->>'next_at')::timestamptz, now() + interval '1 hour', 'returns next booking');
delete from public.chat_in;
insert into public.chat_in (chat_id, kind, key, data) values
  (pg_temp.shell(), 'keys', 'long', repeat('é',1024)), (pg_temp.shell(), 'keys', 'end', '!');
select is(octet_length(pg_temp.take() #>> '{commands,0,data}'), 2048, 'limit merging by UTF-8 bytes');
select is(public.chat_inbox_take(pg_temp.worker(), pg_temp.run(), array[pg_temp.shell()], '{}',
          array[pg_temp.command('long')]) #>> '{commands,0,terminal_started}', 'false',
  'a live chat outside the ready terminals needs a separate handoff');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select throws_ok($$ select pg_temp.take() $$, '55000',
  'This worker no longer owns its chat inbox', 'another account cannot use the combined claim');
select * from finish();
rollback;
