-- supabase test db
begin;
select plan(13);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims',
           json_build_object('sub', who, 'role', 'authenticated')::text, true);
$$;

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
insert into public.workers (id, name) values
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'desk');
insert into public.agent_subscriptions (id, name, events, note) values
  ('51515151-5151-4515-8515-515151515151', 'New PRs', '{opened}', 'Review it.'),
  ('52525252-5252-4525-8525-525252525252', 'Merged', '{closed}', null);
select lives_ok(
  $$insert into public.agent_roles (id, name, subscriptions) values
    ('70707070-7070-4707-8707-707070707070', 'Reviewer',
     '{51515151-5151-4515-8515-515151515151}')$$,
  'a role is kept');
select throws_ok(
  $$insert into public.agent_roles (name) values ('  ')$$,
  '23514', null, 'never without a name');

insert into public.chats (id, worker_id, agent, roles) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'claude',
   '{70707070-7070-4707-8707-707070707070}');
select results_eq(
  $$select from_role, note, target from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$,
  $$values ('51515151-5151-4515-8515-515151515151'::uuid, 'Review it.', null::text)$$,
  'a chat begun with a role is subscribed as it says');

-- The worker finds the repository, and sees what is there.
update public.chat_subscriptions set target = 'me/app', seen = '{"1": {}}'
  where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';

update public.agent_roles
  set subscriptions = '{51515151-5151-4515-8515-515151515151,52525252-5252-4525-8525-525252525252}'
  where name = 'Reviewer';
select is(
  (select count(*)::int from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  2, 'a subscription added to the role reaches its chats');
select is(
  (select seen::text from public.chat_subscriptions
    where from_role = '51515151-5151-4515-8515-515151515151'),
  '{"1": {}}', 'leaving what the others have seen');

update public.agent_subscriptions set events = '{opened,pushed}', note = 'Look.'
  where name = 'New PRs';
select results_eq(
  $$select events, note, target from public.chat_subscriptions
    where from_role = '51515151-5151-4515-8515-515151515151'$$,
  $$values ('{opened,pushed}'::text[], 'Look.', 'me/app')$$,
  'a kept subscription changed changes the chats''');

update public.agent_subscriptions set target = 'me/other'
  where name = 'New PRs';
select results_eq(
  $$select target, seen from public.chat_subscriptions
    where from_role = '51515151-5151-4515-8515-515151515151'$$,
  $$values ('me/other', null::jsonb)$$,
  'another repository starts afresh');

-- One the chat was given by hand stays whatever its roles do.
insert into public.chat_subscriptions (chat_id, target) values
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'me/own');
update public.chats set roles = '{}'
  where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
select results_eq(
  $$select target from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$,
  $$values ('me/own')$$,
  'a role taken takes its subscriptions, not the chat''s own');

update public.chats set roles = '{70707070-7070-4707-8707-707070707070}'
  where id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc';
select is(
  (select count(*)::int from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  3, 'given again, subscribed again');

delete from public.agent_subscriptions where name = 'Merged';
select is(
  (select count(*)::int from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'),
  2, 'a kept subscription deleted leaves its chats');

delete from public.agent_roles where name = 'Reviewer';
select results_eq(
  $$select target from public.chat_subscriptions
    where chat_id = 'cccccccc-cccc-4ccc-8ccc-cccccccccccc'$$,
  $$values ('me/own')$$,
  'a role deleted leaves them too');

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select is_empty(
  $$select name from public.agent_roles
    union all select name from public.agent_subscriptions$$,
  'another sees none of them');
select throws_ok(
  $$insert into public.agent_roles (name, user_id) values
    ('Rm', '11111111-1111-4111-8111-111111111111')$$,
  '42501', null, 'nor makes one for the first');

select * from finish();
rollback;
