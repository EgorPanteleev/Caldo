begin;
select plan(15);
create function pg_temp.id(n int) returns uuid language sql immutable as $$
  select ('fb111111-1111-4111-8111-' || lpad(n::text, 12, '0'))::uuid
$$;
insert into auth.users (id) values (pg_temp.id(1)), (pg_temp.id(2));
set local role authenticated;
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000001';
insert into public.workers(id,name) values (pg_temp.id(3),'worker');
insert into public.agent_accounts(id,worker_id,agent,state,email) values
  (pg_temp.id(4),pg_temp.id(3),'claude','ready','one@example.org');
insert into public.agent_allow_sets(id,name) values (pg_temp.id(5),'Build'),(pg_temp.id(6),'Merge');
insert into public.agent_roles(id,name,allow_sets) values
  (pg_temp.id(7),'Orchestrator',array[pg_temp.id(5)]),
  (pg_temp.id(8),'Worker','{}'), (pg_temp.id(9),'Reviewer',array[pg_temp.id(6)]);
insert into public.chats(id,worker_id,agent,permission,roles) values
  (pg_temp.id(10),pg_temp.id(3),'codex','worktree',array[pg_temp.id(7)]);

create function pg_temp.launch(extra jsonb, mode text default 'worktree', grants uuid[] default '{}')
returns uuid language sql as $$
  select (public.start_agent_subchat(pg_temp.id(10),mode,grants,
    jsonb_build_object('worker_id',pg_temp.id(3),'agent','claude','account',pg_temp.id(4),
      'prompt','Build it','permission','ask','roles',array[pg_temp.id(8)],
      'dir','/elsewhere','mode','terminal','session','bogus') || extra)->>'id')::uuid
$$;
select lives_ok($$select pg_temp.launch('{}')$$,'one-step role and agent change');
select results_eq(
  $$select agent,account,prompt,permission,roles,mode,dir,session from public.chats where parent_id=pg_temp.id(10)$$,
  $$values ('claude'::text,pg_temp.id(4),'Build it'::text,'ask'::text,array[pg_temp.id(8)],'chat'::text,null::text,null::text)$$,
  'only supported fields reach the child');
select throws_ok($$select pg_temp.launch('{"permission":"full"}')$$,'42501',null,'higher mode refused');
select throws_ok($$select pg_temp.launch('{"permission":"unknown"}')$$,'42501',null,'unknown mode refused');
select throws_ok($$select pg_temp.launch('{"agent":"shell"}')$$,'42501',null,'unrestricted shell refused');
select throws_ok($$select pg_temp.launch('{"agent":"codex"}')$$,'42501',null,'wrong account refused');
select throws_ok($$select pg_temp.launch(jsonb_build_object('roles',array[pg_temp.id(9)]),'worktree',array[pg_temp.id(6)])$$,
  '42501',null,'role may not add grants absent from the current parent');
select throws_ok($$select pg_temp.launch(jsonb_build_object('allow_sets',array[pg_temp.id(6)]),'worktree',array[pg_temp.id(6)])$$,
  '42501',null,'direct sets are checked too');
select throws_ok($$select pg_temp.launch(jsonb_build_object('roles',array[pg_temp.id(7)]))$$,
  '42501',null,'cannot pass grants missing at launch');
select lives_ok($$select pg_temp.launch(jsonb_build_object('allow_sets',array[pg_temp.id(5)]),'worktree',array[pg_temp.id(5)])$$,
  'can delegate a set held via a role');
update public.agent_roles set allow_sets=array[pg_temp.id(6)] where id=pg_temp.id(8);
select throws_ok($$select pg_temp.launch('{}')$$,'42501',null,'rechecks edited role at insert');
update public.chats set permission='read-only' where id=pg_temp.id(10);
select throws_ok($$select pg_temp.launch('{"permission":"read","roles":[]}')$$,'42501',null,'stale caller refused');
select lives_ok($$select pg_temp.launch('{"permission":"read","roles":[]}', 'read')$$,'legacy read parent may delegate read');
select is((select count(*) from public.chats where parent_id=pg_temp.id(10)),3::bigint,'no extra rows');
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000002';
select throws_ok($$select pg_temp.launch('{"permission":"read","roles":[]}', 'read')$$,'42501',null,'cross-owner refused');
select * from finish();
rollback;
