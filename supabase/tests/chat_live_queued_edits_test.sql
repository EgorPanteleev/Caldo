begin;
select plan(14);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
set local role authenticated;
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';

insert into public.chats (id, agent, mode, state, updated_at) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'codex', 'chat', 'finished', '2026-01-01Z');
insert into public.chat_in (chat_id, kind, key, data) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'empty', '  '),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'limit1', 'Continue'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'a', 'Original'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'line', 'b', 'Original');
create temporary table lines as select chat_id, id, key from public.chat_in;

select is((select first_message_excerpt from public.chats), 'Original', 'insert sets the title');
select is((select public.edit_live_queued_message(chat_id, id, key, 'Original', 0, 'Later')
  from lines where key = 'b'), '{"edit_version":1,"excerpt":null}'::jsonb,
  'a later line with the same words cannot change the title');
select is((select first_message_excerpt from public.chats), 'Original', 'original title remains');
select is((select public.edit_live_queued_message(chat_id, id, key, 'Original', 0, E'Changed\n  words')
  from lines where key = 'a'), '{"edit_version":1,"excerpt":"Changed words"}'::jsonb,
  'first eligible line returns the normalized excerpt');
select results_eq($$select state, updated_at, first_message_excerpt from public.chats$$,
  $$values ('finished'::text, '2026-01-01Z'::timestamptz, 'Changed words'::text)$$,
  'the saved title changes without reporting worker activity');
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 0, 'Stale')
  from lines where key = 'a'), null::jsonb, 'stale version loses');
set local request.jwt.claims =
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 1, 'Other')
  from lines where key = 'a'), null::jsonb, 'another account cannot edit');
set local request.jwt.claims =
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
update public.chat_in set delivery_owner = gen_random_uuid() where key = 'a';
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 1, 'Claimed')
  from lines where key = 'a'), null::jsonb, 'worker claim wins');
update public.chat_in set delivery_owner = null, delivery_started = true where key = 'a';
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 1, 'Started')
  from lines where key = 'a'), null::jsonb, 'delivery already started');
update public.chat_in set delivery_started = false, delivery_issue = 'failed' where key = 'a';
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 1, 'Failed')
  from lines where key = 'a'), null::jsonb, 'delivery issue blocks editing');
update public.chat_in set delivery_issue = null where key = 'a';
update public.chats set title = 'Custom';
select is((select public.edit_live_queued_message(chat_id, id, key, E'Changed\n  words', 1, 'Next')
  from lines where key = 'a'), '{"edit_version":2,"excerpt":null}'::jsonb, 'custom title protected');
update public.chats set title = '', prompt = 'Instructions';
select is((select public.edit_live_queued_message(chat_id, id, key, 'Next', 2, 'Again')
  from lines where key = 'a'), '{"edit_version":3,"excerpt":null}'::jsonb, 'prompt protected');
update public.chats set prompt = '', first_message_seq = 7, first_message_excerpt = 'Confirmed';
select is((select public.edit_live_queued_message(chat_id, id, key, 'Again', 3, 'Last')
  from lines where key = 'a'), '{"edit_version":4,"excerpt":null}'::jsonb, 'confirmed title protected');
select is((select first_message_excerpt from public.chats), 'Confirmed', 'transcript title survives');
select * from finish();
rollback;
