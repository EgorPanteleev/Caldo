-- supabase test db
begin;
select plan(5);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

create function pg_temp.act_as(who uuid) returns void language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims',
           json_build_object('sub', who, 'role', 'authenticated')::text, true);
$$;

select pg_temp.act_as('11111111-1111-4111-8111-111111111111');
select lives_ok(
  $$insert into public.agent_allows (rule) values ('Bash(gh pr merge *)')$$,
  'a command is allowed');
select throws_ok(
  $$insert into public.agent_allows (rule) values ('Bash(gh pr merge *)')$$,
  '23505', null, 'once');
select throws_ok(
  $$insert into public.agent_allows (rule) values ('  ')$$,
  '23514', null, 'and never as nothing');

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select is_empty(
  $$select rule from public.agent_allows$$,
  'another sees none of them');
select throws_ok(
  $$insert into public.agent_allows (rule, user_id) values
    ('Bash(rm *)', '11111111-1111-4111-8111-111111111111')$$,
  '42501', null, 'nor allows anything for the first');

select * from finish();
rollback;
