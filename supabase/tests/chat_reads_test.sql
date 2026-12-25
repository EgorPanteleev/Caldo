begin;
select plan(10);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

insert into public.chats (id, user_id, agent, updated_at) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'codex', '2025-01-01 00:00Z'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '22222222-2222-4222-8222-222222222222', 'codex', '2025-01-01 00:00Z');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);

select is(public.sync_chat_reads(auth.uid(), '2025-01-01', '[
  {"chat_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","seq":5},
  {"chat_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","seq":8},
  {"chat_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","seq":9}
]')->'reads', '{"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa":8}'::jsonb,
  'only positions for chats on this account are returned');
select is((public.sync_chat_reads(auth.uid(), '2025-01-02', '[]')->>'since')::timestamptz,
  '2025-01-01'::timestamptz, 'a new installation shares the original baseline');
select is(public.sync_chat_reads(auth.uid(), '2025-01-02', '[
  {"chat_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","seq":4}
]')->'reads', '{"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa":8}'::jsonb,
  'an older device learns the later position without moving it back');
select is((select read_seq from public.chats), 8, 'list rows carry the shared marker');
select is((select updated_at from public.chats), '2025-01-01 00:00Z'::timestamptz,
  'reading does not reorder the list');
select throws_ok($$select public.sync_chat_reads('22222222-2222-4222-8222-222222222222', now(), '[]')$$,
  '22023', 'Invalid chat reads', 'an account change prevents replay');
select throws_ok($$select public.sync_chat_reads(auth.uid(), now(),
  (select jsonb_agg('{}'::jsonb) from generate_series(1,101)))$$,
  '22023', 'Invalid chat reads', 'an oversized request is rejected');

select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}', true);
select is((select read_seq from public.chats), -1, 'other accounts are unchanged');
select is_empty('select * from public.chat_read_starts', 'the baseline is private');
reset role;
select function_privs_are('public', 'sync_chat_reads', array['uuid','timestamp with time zone','jsonb'],
  'anon', array[]::text[], 'anonymous clients cannot sync reads');
select * from finish();
rollback;
