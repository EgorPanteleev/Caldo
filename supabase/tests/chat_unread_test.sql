-- supabase test db
begin;
select plan(4);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims',
           json_build_object('sub', who, 'role', 'authenticated')::text, true);
$$;

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
insert into public.workers (id, name)
  values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'codex desk');
insert into public.chats (id, worker_id, agent, mode, state, updated_at)
  values ('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
          'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
          'codex', 'chat', 'finished', '2026-11-20 09:30+00');

insert into public.chat_items (chat_id, id, seq, kind) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 0, 'text');
select ok(
  (select updated_at > '2026-11-20 09:30+00' and state = 'finished'
    from public.chats where id = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'),
  'a Codex reply saved after the turn finishes refreshes unread counts');

update public.chats set updated_at = '2026-11-20 09:30+00'
  where id = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd';
insert into public.chat_items (chat_id, id, seq, kind, body) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'reply', 0, 'text',
   '{"text":"Saved again."}')
  on conflict (chat_id, id) do update set body = excluded.body;
select is(
  (select updated_at from public.chats where id = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'),
  '2026-11-20 09:30+00'::timestamptz,
  'rewriting a reply does not affect unread counts');

insert into public.chat_items (chat_id, id, seq, kind) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'command', 1, 'tool');
select is(
  (select updated_at from public.chats where id = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'),
  '2026-11-20 09:30+00'::timestamptz,
  'a tool item does not affect unread counts');

insert into public.chat_items (chat_id, id, seq, kind) values
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'question', 2, 'ask');
select ok(
  (select updated_at > '2026-11-20 09:30+00'
    from public.chats where id = 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'),
  'a new question refreshes unread counts');
select * from finish();
rollback;
