begin;
select plan(16);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
create function pg_temp.id(i int) returns uuid language sql immutable as $$
  select ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbb' || i)::uuid;
$$;
set local role authenticated;
set local request.jwt.claims = '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}';
insert into public.agent_projects (id, name, colour) values (pg_temp.id(9), 'Work', 'blue');
insert into public.chats (id, agent, project_id) values
  (pg_temp.id(1), 'codex', null), (pg_temp.id(2), 'claude', pg_temp.id(9));
insert into public.chat_items (chat_id, id, seq, kind, body, at) values
  (pg_temp.id(1), 'one', 5, 'text', '{"text":"A.*%_"}', '2026-01-01'),
  (pg_temp.id(2), 'two', 1, 'user', '{"text":"a.*%_", "sender":{"id":"a"}}', '2026-01-01'),
  (pg_temp.id(2), 'tool', 2, 'tool', '{"text":"a.*%_"}', now()),
  (pg_temp.id(2), 'edit', 3, 'user', '{"text":"a.*%_", "edit":"two"}', now()),
  (pg_temp.id(2), 'other', 4, 'text', '{"text":"a.12345"}', now()),
  (pg_temp.id(1), 'a', 1, 'text', '{"text":"a.*%_"}', null),
  (pg_temp.id(1), 'b', 1, 'text', '{"text":"a.*%_"}', null),
  (pg_temp.id(1), 'c', 2, 'text', '{"text":"a.*%_"}', null);
insert into public.chat_items (chat_id, id, seq, kind, body)
select pg_temp.id(1), 'long'||i, i, 'text',
  jsonb_build_object('text', repeat('x', 5000) || 'Find me' || repeat('y', 5000), 'files', 'private')
from generate_series(10,50) i;

select is(public.chat_message_search(''), '[]'::jsonb, 'empty input');
select is(jsonb_array_length(public.chat_message_search('a.*%_')), 5, 'literal match excludes tools and edits');
select is(public.chat_message_search('a.*%_')#>>'{0,id}', 'two', 'descending chat tie');
select is(public.chat_message_search('a.*%_', pg_temp.id(9))#>>'{0,body,sender}', '{}', 'sender marker only');
select is(jsonb_array_length(public.chat_message_search('a.*%_', pg_temp.id(9))), 1, 'project scope');
select is(public.chat_message_search('a.*%_', null, '2026-01-01', pg_temp.id(2), 1, 'two')#>>'{0,id}', 'one', 'next chat');
select is(public.chat_message_search('a.*%_', null, '2026-01-01', pg_temp.id(1), 5, 'one')#>>'{0,id}', 'c', 'dated to legacy');
select is(public.chat_message_search('a.*%_', null, null, pg_temp.id(1), 2, 'c')#>>'{0,id}', 'b', 'legacy sequence');
select is(public.chat_message_search('a.*%_', null, null, pg_temp.id(1), 1, 'b')#>>'{0,id}', 'a', 'legacy ID tie');
select is(jsonb_array_length(public.chat_message_search('f')), 31, 'one character, bounded lookahead');
select ok(public.chat_message_search('find ME')#>>'{0,body,text}' like '%Find me%', 'keeps the original match');
select ok(length(public.chat_message_search('find me')#>>'{0,body,text}') < 512, 'bounded preview');
select ok(public.chat_message_search('find me')#>'{0,body,files}' is null, 'no attachments');

set local request.jwt.claims = '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}';
select is(public.chat_message_search('find me'), '[]'::jsonb, 'another owner cannot read messages');
select is(public.chat_message_search('a.*%_', pg_temp.id(9)), '[]'::jsonb, 'project ID cannot grant access');
reset role;
select function_privs_are('public','chat_message_search',
  array['text','uuid','timestamp with time zone','uuid','integer','text'],
  'anon',array[]::text[],'anonymous reads forbidden');
select * from finish();
rollback;
