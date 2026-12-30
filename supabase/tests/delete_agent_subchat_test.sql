begin;
select plan(14);
create function pg_temp.id(n int) returns uuid language sql immutable as $$
  select ('fa111111-1111-4111-8111-' || lpad(n::text, 12, '0'))::uuid
$$;
insert into auth.users (id) values (pg_temp.id(1)), (pg_temp.id(2));
set local role authenticated;
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000001';
insert into public.workers(id,name) values (pg_temp.id(3),'worker');
insert into public.chats(id,worker_id,agent,permission) values
  (pg_temp.id(4),pg_temp.id(3),'codex','read-only');
create function pg_temp.launch(mode text) returns uuid language sql as $$
  select (public.start_agent_subchat(pg_temp.id(4),mode,'{}',
    jsonb_build_object('worker_id',pg_temp.id(3),'agent','codex','prompt','Work',
      'permission','read','agent_created',false))->>'id')::uuid
$$;
create temp table made as select pg_temp.launch('read') as child;
select ok(exists (select 1 from caldo_subchats.created where chat_id=(select child from made)),
  'the RPC records the origin independently of supplied fields');
insert into public.chats(id,worker_id,agent,parent_id) values
  (pg_temp.id(5),pg_temp.id(3),'codex',pg_temp.id(4)),
  (pg_temp.id(6),pg_temp.id(3),'codex',(select child from made));
update public.chats set prompt='Work' where id=pg_temp.id(5);
select is((select count(*) from caldo_subchats.created),1::bigint,
  'app inserts and edits do not create receipts');
select ok(not public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'read'),'read protects app children');
select throws_ok($$select public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'full')$$,
  '42501',null,'an old Full launch cannot override the current permission');
select ok(public.delete_agent_subchat(pg_temp.id(4),(select child from made),'read'),'read can delete an agent child');
select is((select count(*) from public.chats where id=pg_temp.id(6)),0::bigint,'deletion cascades');
update public.chats set permission='ask' where id=pg_temp.id(4);
select ok(not public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'ask'),'ask protects app children');
select ok(public.delete_agent_subchat(pg_temp.id(4),pg_temp.launch('ask'),'ask'),'ask can delete an agent child');
update public.chats set permission='worktree' where id=pg_temp.id(4);
select ok(not public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'worktree'),'worktree protects app children');
select ok(public.delete_agent_subchat(pg_temp.id(4),pg_temp.launch('worktree'),'worktree'),'worktree can delete an agent child');
update public.chats set permission='full-access' where id=pg_temp.id(4);
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000002';
select throws_ok($$select public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'full')$$,
  '42501',null,'cross-owner refused');
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000001';
insert into public.chats(id,worker_id,agent,parent_id) values
  (pg_temp.id(7),pg_temp.id(3),'codex',pg_temp.id(5));
select ok(not public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(7),'full'),'Full cannot target a grandchild');
select ok(public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'full'),'Full can delete an app child');
update public.chats set state='ended' where id=pg_temp.id(4);
select throws_ok($$select public.delete_agent_subchat(pg_temp.id(4),pg_temp.id(5),'full')$$,
  '42501',null,'ended caller refused');
select * from finish();
rollback;
