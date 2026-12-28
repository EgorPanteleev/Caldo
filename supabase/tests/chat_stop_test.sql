begin;
select plan(19);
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
create function pg_temp.chat() returns uuid language sql immutable as $$
  select 'dddddddd-dddd-4ddd-8ddd-ddddddddddd1'::uuid;
$$;
create function pg_temp.take() returns jsonb language sql as $$
  select public.chat_inbox_take(pg_temp.worker(), pg_temp.run(),
    array[pg_temp.chat()], '{}', '{}', array[pg_temp.chat()]) #> '{commands,0}';
$$;

insert into public.workers (id, name) values (pg_temp.worker(), 'Desk');
insert into public.chats (id, worker_id, agent, mode, state)
  values (pg_temp.chat(), pg_temp.worker(), 'codex', 'chat', 'new');
select ok(public.chat_inbox_open(pg_temp.worker(), pg_temp.run()), 'open the inbox');
select ok(public.stop_chat_opening(pg_temp.chat(), 'first') ? 'cancelled_at', 'cancel before claim');
select is((select state from public.chats), 'ended', 'the worker can no longer claim it');
select is(public.stop_chat_opening(pg_temp.chat(), 'second')->>'queued', 'false', 'already stopped');
update public.chats set state = 'waiting';
select is(public.stop_chat_opening(pg_temp.chat(), 'held')->>'queued', 'false', 'leave drafts alone');
select is_empty('select * from public.chat_in', 'no leftover cancellation can stop a later start');
update public.chats set state = 'running';
select is(public.stop_chat_opening(pg_temp.chat(), 'claimed')->>'queued', 'true', 'stop after claim');
select results_eq('select kind, key, data from public.chat_in',
  $$ values ('stop'::text, 'claimed'::text, 'startup'::text) $$, 'the launch check sees the marker');
select is(pg_temp.take()->>'control_started', null, 'startup stops retain their regular handoff');
update public.chat_in set data = 'startup/restart-key';
select is(pg_temp.take()->>'control_started', null, 'a targeted stop needs the worker to match the key');
delete from public.chat_in;

insert into public.chat_in (chat_id, kind, key) values
  (pg_temp.chat(), 'line', 'first'), (pg_temp.chat(), 'interrupt', 'second');
select is(pg_temp.take()->>'key', 'first', 'an interrupt stays behind prior input');
delete from public.chat_in where key = 'first';
select is(public.chat_inbox_take(pg_temp.worker(), pg_temp.run(), array[pg_temp.chat()], '{}', '{}')
  #>> '{commands,0,delivery_started}', 'false', 'older workers can still call begin');
select is(public.chat_inbox_take(pg_temp.worker(), pg_temp.run(), array[pg_temp.chat()], '{}', '{}', '{}')
  #>> '{commands,0,control_started}', null, 'sleeping programs require preparation');
select is(pg_temp.take()->>'control_started', 'true', 'the claim authorizes an immediate interrupt');
select is(pg_temp.take()->>'delivery_started', 'true', 'a lost response leaves a durable handoff');
select is(pg_temp.take()->>'control_started', null, 'no permission to interrupt twice');
delete from public.chat_in;
insert into public.chat_in (chat_id, kind, key) values (pg_temp.chat(), 'stop', 'stop');
select is(pg_temp.take()->>'control_started', 'true', 'a full stop can go immediately too');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(public.stop_chat_opening(pg_temp.chat(), 'other')->>'queued', 'false', 'another owner cannot stop it');
select throws_ok($$ select pg_temp.take() $$, '55000',
  'This worker no longer owns its chat inbox', 'the combined handoff still checks the run');
select * from finish();
rollback;
