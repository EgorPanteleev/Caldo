begin;
select plan(24);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

create function pg_temp.chat() returns uuid language sql immutable as $$
  select 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'::uuid;
$$;
insert into public.chats (id, agent, mode, state) values
  (pg_temp.chat(), 'codex', 'chat', 'waiting');

select is(public.send_chat_line_now(pg_temp.chat(), 'a', 'First', null, true)->>'state',
  'new', 'one call saves text and starts');
select is((select first_message_excerpt from public.chats), 'First', 'title saved with Start');
update public.chats set state = 'waiting';
select is(public.send_chat_line_now(pg_temp.chat(), 'a', 'First', null, true)->>'state',
  'waiting', 'a duplicate receipt cannot start twice');
select is((select count(*) from public.chat_in), 1::bigint, 'one message');

select is(public.start_chat_after_lines(pg_temp.chat(), array['b','c'])->>'state',
  'waiting', 'start arrives ahead of an upload');
select is(public.send_chat_line_now(pg_temp.chat(), 'b', 'Photo', '[{"name":"img"}]', false)->>'state',
  'waiting', 'still waiting for the rest');
select is(public.send_chat_line_now(pg_temp.chat(), 'c', 'Last', null, false)->>'state',
  'new', 'the last receipt releases the chat without another client call');

update public.chats set state = 'waiting';
select is(public.send_chat_line_now(pg_temp.chat(), 'd', 'Ahead', null, false)->>'state',
  'waiting', 'ordinary send does not start');
select is(public.start_chat_after_lines(pg_temp.chat(), array['d'])->>'state',
  'new', 'Start can arrive after commit and before the send reply');

update public.chats set state = 'waiting';
select public.start_chat_after_lines(pg_temp.chat(), array['e']);
select public.stop_chat_opening(pg_temp.chat(), 'cancel');
select is(public.send_chat_line_now(pg_temp.chat(), 'e', 'Late', null, false)->>'state',
  'waiting', 'Stop cancels the pending launch');
select public.start_chat_after_lines(pg_temp.chat(), array['f']);
insert into public.chat_in (chat_id, kind, key, data) values (pg_temp.chat(), 'stop', 'stop', 'startup');
select is(public.send_chat_line_now(pg_temp.chat(), 'race', 'Delayed', null, true)->>'state',
  'waiting', 'an early Stop can arrive before a combined send and Start');
delete from public.chat_in where key = 'stop';
select is(public.send_chat_line_now(pg_temp.chat(), 'f', 'Late', null, false)->>'state',
  'waiting', 'early startup Stop cancels too');
select public.start_chat_after_lines(pg_temp.chat(), array['g','h']);
select ok(public.send_chat_line(pg_temp.chat(), 'g', 'Replay', null), 'replay still delivers');
select is(public.send_chat_line_now(pg_temp.chat(), 'h', 'Original', null, false)->>'state',
  'waiting', 'a replay cannot satisfy the launch');
delete from public.chat_in where key = 'h';
select is(public.start_chat_after_lines(pg_temp.chat(), array['h'])->>'state',
  'waiting', 'a withdrawn receipt is insufficient');
select public.start_chat_after_lines(pg_temp.chat(), array['abandoned']);
update public.chats set state = 'ended';
update public.chats set state = 'waiting';
select is(public.send_chat_line_now(pg_temp.chat(), 'abandoned', 'Old', null, false)->>'state',
  'waiting', 'a previous wait cannot release a new one');
select throws_ok($$ select public.start_chat_after_lines(pg_temp.chat(), array[]::text[]) $$,
  '22023', null, 'an empty list cannot start');
select public.start_chat_after_lines(pg_temp.chat(), array['late']);
reset role;
update public.chat_start_requests set expires_at = now() - interval '1 minute';
set local role authenticated;
select is(public.send_chat_line_now(pg_temp.chat(), 'late', 'Late', null, false)->>'state',
  'waiting', 'an expired request cannot start');
select throws_ok($$ select * from public.chat_start_requests $$, '42501', null, 'requests are private');
select public.start_chat_after_lines(pg_temp.chat(), array['owner']);
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(public.start_chat_after_lines(pg_temp.chat(), array['late']), null, 'a different owner cannot start');
select throws_ok($$select public.send_chat_line_now(pg_temp.chat(), 'x', 'bad', null, true)$$,
  '22023', null, 'a different owner cannot submit');
select public.stop_chat_opening(pg_temp.chat(), 'other-user');
reset role;
select is((select count(*) from public.chat_start_requests), 1::bigint,
  'a different owner cannot cancel');
select is((select keys from public.chat_start_requests), array['owner'],
  'a different owner cannot replace the request');
select is((select state from public.chats), 'waiting', 'the chat is still held');
select * from finish();
rollback;
