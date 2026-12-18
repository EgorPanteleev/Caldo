begin;
select plan(5);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

insert into public.chats (id, user_id, agent) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'codex'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '11111111-1111-4111-8111-111111111111', 'codex'),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', '22222222-2222-4222-8222-222222222222', 'codex');

insert into public.chat_items (chat_id, user_id, id, seq, kind, at)
select chat, owner, id, seq, kind, at
from (values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid, '11111111-1111-4111-8111-111111111111'::uuid, 'read', 1, 'text', '2026-11-20 11:00+00'::timestamptz),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'reply', 2, 'text', null),
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111', 'tool', 3, 'tool', '2026-11-20 11:00+00'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '11111111-1111-4111-8111-111111111111', 'at-anchor', 1, 'text', '2026-11-20 10:00+00'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '11111111-1111-4111-8111-111111111111', 'ask', 2, 'ask', '2026-11-20 11:00+00'),
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', '22222222-2222-4222-8222-222222222222', 'other', 3, 'text', '2026-11-20 11:00+00')
) items(chat, owner, id, seq, kind, at);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);

select results_eq(
  $$select * from public.chat_unread_counts('[
    {"chat_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","after_seq":1},
    {"chat_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","after_at":"2026-11-20T10:00:00Z"}
  ]') order by chat_id$$,
  $$values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid, 1::bigint),
           ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid, 1::bigint)$$,
  'one batch counts replies and questions from each device anchor'
);

select results_eq(
  $$select unread from public.chat_unread_counts('[
    {"chat_id":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa","after_seq":99}
  ]')$$,
  $$values (0::bigint)$$,
  'a visible chat with no unread items returns a zero'
);

select is_empty(
  $$select * from public.chat_unread_counts('[
    {"chat_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","after_seq":0}
  ]')$$,
  'ordinary unread requests only return the signed-in account’s chats'
);

select is_empty(
  $$select * from public.chat_unread_counts((
    select jsonb_agg(jsonb_build_object('chat_id', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'after_seq', 0))
    from generate_series(1, 101)
  ))$$,
  'requests larger than the client batch are ignored'
);

reset role;
select function_privs_are(
  'public', 'chat_unread_counts', array['jsonb'], 'anon', array[]::text[],
  'only authenticated clients can invoke the count RPC'
);

select * from finish();
rollback;
