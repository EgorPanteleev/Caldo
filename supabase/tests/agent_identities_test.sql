begin;
select plan(46);
create function pg_temp.id(n int) returns uuid language sql immutable as $$
  select ('fa111111-1111-4111-8111-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.identity_of(n int) returns uuid language sql as $$
  select identity_id from public.agent_accounts where id = pg_temp.id(n)
$$;

insert into auth.users (id) values (pg_temp.id(1)), (pg_temp.id(2));
set local role authenticated;
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000001';
insert into public.workers(id,name,agents)
  select pg_temp.id(n), 'worker ' || n,
    '[{"id":"codex","accounts":true,"account_transfer":true},{"id":"claude","accounts":true}]'
      ::jsonb from generate_series(3,8) n;
insert into public.workers(id,name) values (pg_temp.id(9),'unsupported');

-- The same statements old workers and clients use. Matching email alone
-- must never add a grant, even when both logins are ready.
insert into public.agent_accounts(id,worker_id,agent,main,state,name,email,plan,usage) values
  (pg_temp.id(10),pg_temp.id(3),'codex',true,'ready','Personal','one@example.org','Pro','{"a":1}'),
  (pg_temp.id(11),pg_temp.id(4),'codex',true,'ready','',' ONE@example.org ','Pro','{"b":2}'),
  (pg_temp.id(12),pg_temp.id(5),'codex',false,'ready','','other@example.org','Free',null),
  (pg_temp.id(13),pg_temp.id(6),'claude',true,'ready','','one@example.org','Pro',null),
  (pg_temp.id(14),pg_temp.id(3),'codex',false,'ready','','one@example.org','Pro',null),
  (pg_temp.id(15),pg_temp.id(6),'codex',false,'ready','',E' \n\t ','Free',null),
  (pg_temp.id(16),pg_temp.id(8),'codex',false,'new','','one@example.org','Free',null);

select is((select count(*) from public.agent_identities), 7::bigint, 'one identity per legacy insert');
select isnt(pg_temp.identity_of(10), pg_temp.identity_of(11), 'no automatic email merge');
select is((select email from public.agent_identities where id = pg_temp.identity_of(16)),
  null::text, 'a pending login cannot claim an email');
select ok(exists(select 1 from pg_publication_tables where pubname = 'supabase_realtime'
  and tablename = 'agent_identities'), 'identity changes are published');
select throws_ok($$update public.agent_accounts set identity_id = pg_temp.identity_of(10)
  where id = pg_temp.id(11)$$, '42501', null, 'cannot relink directly');
select throws_ok($$insert into public.agent_accounts(worker_id, agent, identity_id)
  values (pg_temp.id(8), 'codex', pg_temp.identity_of(10))$$,
  '42501', null, 'cannot smuggle a binding into a legacy insert');
select throws_ok($$update public.agent_identities set email = 'other@example.org'$$,
  '42501', null, 'identity verification is not a user-editable field');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(10), pg_temp.id(12))$$,
  '22023', null, 'different email');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(10), pg_temp.id(13))$$,
  '22023', null, 'different provider');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(10), pg_temp.id(14))$$,
  '23505', null, 'one binding per worker and identity');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(15), pg_temp.id(15))$$,
  '22023', null, 'blank email');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(10), pg_temp.id(16))$$,
  '22023', null, 'login is not ready');
insert into public.chats(id,worker_id,agent,account)
  values(pg_temp.id(20),pg_temp.id(4),'codex',pg_temp.id(11));
select is(public.link_agent_account(pg_temp.identity_of(10),pg_temp.id(11)),pg_temp.id(11),
  'link checks the normalized email and preserves the login ID');
select is((select account from public.chats where id=pg_temp.id(20)),
  pg_temp.id(11), 'chat keeps its foreign key');
select is((select usage from public.agent_accounts where id=pg_temp.id(11)),
  '{"b":2}'::jsonb, 'usage stays worker-local');
select is((select name from public.agent_accounts where id=pg_temp.id(11)),
  'Personal','link uses the identity name');
update public.agent_accounts set name='Home' where id=pg_temp.id(11);
select is((select name from public.agent_identities where id=pg_temp.identity_of(10)),
  'Home','legacy rename reaches identity');
select is((select name from public.agent_accounts where id=pg_temp.id(10)),
  'Home','legacy rename reaches other login');
update public.agent_identities set name='Shared' where id=pg_temp.identity_of(10);
select is((select count(*) from public.agent_accounts where name='Shared'),
  2::bigint,'identity rename reaches both logins');
update public.agent_accounts set plan='Business' where id=pg_temp.id(10);
select is((select plan from public.agent_identities where id=pg_temp.identity_of(10)),
  'Business','provider probe updates plan');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(10),
  pg_temp.id(3),false)$$, '22023', null, 'main requires sign out');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(10),
  pg_temp.id(9),true)$$, '22023', null, 'unsupported worker');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(10),
  pg_temp.id(3),true)$$, '23505', null, 'duplicate assignment');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(16),
  pg_temp.id(3),true)$$, '22023', null, 'unverified login cannot be shared');

create temp table fixture as select pg_temp.identity_of(10) as shared,
  pg_temp.identity_of(12) as extra,
  public.set_agent_account_worker(pg_temp.identity_of(10),pg_temp.id(5),true) as local;
select is((select state from public.agent_accounts where id=(select local from fixture)),
  'new','local sign-in uses existing worker flow');
select throws_ok($$update public.agent_accounts set state='ready',email='other@example.org'
  where id=(select local from fixture)$$,'23514',null,'another email cannot replace the shared identity');
select throws_ok($$update public.agent_accounts set state='ready' where id=(select local from fixture)$$,
  '23514',null,'missing email is not proof');
update public.agent_accounts set state='ready', email='one@example.org', plan='Pro'
  where id=(select local from fixture);
select throws_ok($$insert into public.chats(worker_id,agent,account)
  values (pg_temp.id(4),'codex',(select local from fixture))$$,
  '23503',null,'chat cannot select another worker login');
insert into public.chats(id,worker_id,agent,account)
  values (pg_temp.id(21),pg_temp.id(5),'codex',(select local from fixture));
select throws_ok($$select public.set_agent_account_worker((select shared from fixture),
  pg_temp.id(5),false)$$,'23503',null,'no accidental fallback on removal');
select throws_ok($$delete from public.agent_accounts where id=(select local from fixture)$$,
  '23503',null,'legacy delete cannot bypass the chat guard');
delete from public.chats where id=pg_temp.id(21);
select is(public.set_agent_account_worker((select shared from fixture),pg_temp.id(5),false),
  null::uuid,'remove unreferenced extra');
delete from public.agent_accounts where id=pg_temp.id(12);
select ok(exists(select 1 from public.agent_identities where id=(select extra from fixture)),
  'identity survives zero workers');

insert into public.agent_identities(agent,name) values ('claude','Work');
create temp table first_login as select id as identity_id,
  public.set_agent_account_worker(id,pg_temp.id(3),true) as login_id
  from public.agent_identities where name='Work';
select is((select name from public.agent_accounts where id=(select login_id from first_login)),
  'Work','a new identity can receive its first local login');
update public.agent_accounts set state='ready',email='work@example.org',plan='Team'
  where id=(select login_id from first_login);
select is((select email from public.agent_identities where id=(select identity_id from first_login)),
  'work@example.org','first verified login supplies identity email');
select is((select plan from public.agent_identities where id=(select identity_id from first_login)),
  'Team','first verified login supplies identity plan');

update public.agent_accounts set state='signed_out',email=null,plan=null,name=''
  where id=pg_temp.id(11);
select isnt(pg_temp.identity_of(11),pg_temp.identity_of(10),'main signs out into a separate slot');
select is((select name from public.agent_identities where id=pg_temp.identity_of(10)),
  'Shared','sign-out leaves shared identity intact');
update public.agent_accounts set state='ready',email='one@example.org' where id=pg_temp.id(11);
select public.link_agent_account(pg_temp.identity_of(10),pg_temp.id(11));
update public.agent_accounts set email='switched@example.org' where id=pg_temp.id(11);
select isnt(pg_temp.identity_of(11),pg_temp.identity_of(10),'main switching emails detaches');
select is((select usage from public.agent_accounts where id=pg_temp.id(11)),
  null::jsonb,'switched login clears cached usage');
select is((select email from public.agent_identities where id=pg_temp.identity_of(10)),
  'one@example.org','other worker still owns the original membership');
delete from public.workers where id=pg_temp.id(4);
select is((select account from public.chats where id=pg_temp.id(20)),
  null::uuid,'legacy removal of a worker can still cascade');
select throws_ok($$delete from public.agent_identities where id=(select shared from fixture)$$,
  '23503',null,'an assigned identity cannot be removed');
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000002';
delete from public.agent_identities where id=(select extra from fixture);
set local request.jwt.claim.sub = 'fa111111-1111-4111-8111-000000000001';
select ok(exists(select 1 from public.agent_identities where id=(select extra from fixture)),
  'another owner cannot remove an unassigned identity');
delete from public.agent_identities where id=(select extra from fixture);
select ok(not exists(select 1 from public.agent_identities where id=(select extra from fixture)),
  'the owner can remove an unassigned identity');
select ok(not has_table_privilege('anon','public.agent_identities','DELETE'),
  'anonymous clients cannot delete identities');
reset role;
delete from auth.users where id=pg_temp.id(1);
select is((select count(*) from public.agent_identities where user_id=pg_temp.id(1)),
  0::bigint,'account deletion cascades');
select * from finish();
rollback;
