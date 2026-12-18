begin;
select plan(20);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
$$;
select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
insert into public.workers (id, name)
  values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'Desk');
insert into public.chats (id, worker_id, agent, state)
  select id::uuid, 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'codex', state
  from (values
    ('dddddddd-dddd-4ddd-8ddd-ddddddddddd1', 'waiting'),
    ('dddddddd-dddd-4ddd-8ddd-ddddddddddd2', 'idle'),
    ('dddddddd-dddd-4ddd-8ddd-ddddddddddd3', 'idle'),
    ('dddddddd-dddd-4ddd-8ddd-ddddddddddd4', 'ended')
  ) chats(id, state);

create function pg_temp.worker() returns uuid language sql immutable as $$
  select 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid;
$$;
create function pg_temp.first_run() returns uuid language sql immutable as $$
  select 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'::uuid;
$$;
create function pg_temp.second_run() returns uuid language sql immutable as $$
  select 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa2'::uuid;
$$;
create function pg_temp.live() returns uuid[] language sql immutable as $$
  select array['dddddddd-dddd-4ddd-8ddd-ddddddddddd2'::uuid,
               'dddddddd-dddd-4ddd-8ddd-ddddddddddd3'::uuid];
$$;
create function pg_temp.command(text) returns bigint language sql stable as $$
  select id from public.chat_in where key = $1;
$$;

insert into public.chat_in (chat_id, kind, data)
  select 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1', 'line', 'held ' || i
  from generate_series(1, 520) i;
insert into public.chat_in (chat_id, kind, key) values
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd2', 'line', 'early'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd2', 'line', 'second'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd3', 'line', 'other'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd4', 'line', 'offline'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd4', 'start', 'restart');

select ok(public.chat_inbox_open(pg_temp.worker(), pg_temp.first_run()), 'the worker opens its inbox');
select set_eq(
  $$ select key from public.chat_inbox_claim(pg_temp.worker(), pg_temp.first_run(), pg_temp.live()) $$,
  $$ values ('early'::text), ('other'), ('restart') $$,
  'held backlog and inactive lines do not hide live heads or their start command');
select ok(public.chat_inbox_begin(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('other')),
  'another chat can start delivery while an earlier row is still claimed');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('other'), false, null),
  'the other chat can acknowledge its command');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('early'), true, null),
  'a failure in preparation leaves the original command for retry');
select set_eq(
  $$ select key from public.chat_inbox_claim(pg_temp.worker(), pg_temp.first_run(), pg_temp.live()) $$,
  $$ values ('restart'::text) $$,
  'a retry on the head keeps later lines in the same live chat waiting');

update public.chat_in set delivery_retry_at = now() where key = 'early';
select ok(public.chat_inbox_open(pg_temp.worker(), pg_temp.second_run()), 'a restarted worker opens its inbox');
select throws_ok(
  $$ select public.chat_inbox_begin(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('early')) $$,
  '55000', 'This worker no longer owns its chat inbox', 'the old process can no longer begin delivery');
select is(
  (select delivery_started from public.chat_inbox_claim(pg_temp.worker(), pg_temp.second_run(), pg_temp.live())
   where key = 'early'), false, 'a command claimed before a restart can be prepared again');
select ok(public.chat_inbox_begin(pg_temp.worker(), pg_temp.second_run(), pg_temp.command('early')),
  'the new worker marks the handoff');
select is(public.chat_inbox_begin(pg_temp.worker(), pg_temp.second_run(), pg_temp.command('early')),
  false, 'a marked command cannot start twice');

select ok(public.chat_inbox_open(pg_temp.worker(), pg_temp.first_run()), 'simulate a crash after the handoff');
select is(
  (select delivery_started from public.chat_inbox_claim(pg_temp.worker(), pg_temp.first_run(), pg_temp.live())
   where key = 'early'), true, 'a possibly delivered command is marked after restart');
select is(public.chat_inbox_finish(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('early'), true, null),
  false, 'the worker cannot release a possibly delivered command for retry');
select ok(public.chat_inbox_finish(pg_temp.worker(), pg_temp.first_run(), pg_temp.command('early'), false, 'Delivery uncertain.'),
  'uncertain delivery is retained as a terminal outcome');
select set_eq(
  $$ select key from public.chat_inbox_claim(pg_temp.worker(), pg_temp.first_run(), pg_temp.live()) $$,
  $$ values ('second'::text), ('restart') $$,
  'later commands proceed once the uncertain outcome has been recorded');

insert into public.chat_later (chat_id, data, key, files, send_at) values
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd2', 'due', 'due', '[{"name":"file"}]', now() - interval '1 minute'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd2', 'cancelled', 'cancelled', null, now()),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd3', 'future', 'future', null, now() + interval '1 hour'),
  ('dddddddd-dddd-4ddd-8ddd-ddddddddddd4', 'inactive', 'inactive', null, now());
delete from public.chat_later where key = 'cancelled';
select is((public.chat_inbox_schedule(pg_temp.worker(), pg_temp.first_run(), pg_temp.live())->>'next_at')::timestamptz,
  now() + interval '1 hour', 'the next wake ignores inactive bookings');
select is((public.chat_inbox_schedule(pg_temp.worker(), pg_temp.first_run(), pg_temp.live())->>'next_at')::timestamptz,
  now() + interval '1 hour', 'promoting again finds the same next booking');
select results_eq(
  $$ select key, data, files from public.chat_in where key in ('due','cancelled','future','inactive') $$,
  $$ values ('due'::text, 'due'::text, '[{"name":"file"}]'::jsonb) $$,
  'the due message was promoted once with the same key and files');

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select throws_ok(
  $$ select public.chat_inbox_claim(pg_temp.worker(), pg_temp.first_run(), pg_temp.live()) $$,
  '55000', 'This worker no longer owns its chat inbox', 'another account cannot claim this inbox');

select * from finish();
rollback;
