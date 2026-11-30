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
  $$insert into public.agent_allow_sets (name, rules)
    values ('Flutter', '{"Bash(flutter test *)","Bash(flutter analyze *)"}')$$,
  'a set is kept');
select throws_ok(
  $$insert into public.agent_allow_sets (name) values ('  ')$$,
  '23514', null, 'never without a name');
select is(
  (select rules[2] from public.agent_allow_sets where name = 'Flutter'),
  'Bash(flutter analyze *)', 'its rules in order');

select pg_temp.act_as('22222222-2222-4222-8222-222222222222');
select is_empty(
  $$select name from public.agent_allow_sets$$,
  'another sees none of them');
select throws_ok(
  $$insert into public.agent_allow_sets (name, user_id) values
    ('Rm', '11111111-1111-4111-8111-111111111111')$$,
  '42501', null, 'nor makes one for the first');

select * from finish();
rollback;
