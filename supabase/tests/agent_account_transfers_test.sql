begin;
select plan(59);
create function pg_temp.id(n int) returns uuid language sql immutable as $$
  select ('fb111111-1111-4111-8111-' || lpad(n::text, 12, '0'))::uuid
$$;
create function pg_temp.key(n int) returns text language sql immutable as $$
  select encode(sha256(int4send(n)), 'base64')
$$;
create function pg_temp.identity_of(n int) returns uuid language sql as $$
  select identity_id from public.agent_accounts where id = pg_temp.id(n)
$$;
create function pg_temp.begin_transfer(n int) returns uuid language sql as $$
  select public.set_agent_account_worker(pg_temp.identity_of(30), pg_temp.id(n), true, pg_temp.id(30))
$$;
create function pg_temp.transfer(n int) returns uuid language sql as $$
  select t.id from public.agent_account_transfers t join public.agent_accounts a on a.id = t.target_id
    where a.worker_id = pg_temp.id(n)
$$;

insert into auth.users (id) values (pg_temp.id(1)), (pg_temp.id(2));
set local role authenticated;
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000001';
insert into public.workers(id,name,agents)
  select pg_temp.id(n),'worker ' || n,
    '[{"id":"codex","accounts":true,"account_transfer":true},{"id":"claude","accounts":true}]'
      ::jsonb from generate_series(3,18) n;
insert into public.agent_accounts(id,worker_id,agent,state,email) values
  (pg_temp.id(30),pg_temp.id(3),'codex','ready','one@example.org'),
  (pg_temp.id(31),pg_temp.id(3),'claude','ready','one@example.org'),
  (pg_temp.id(32),pg_temp.id(3),'codex','signed_out','one@example.org'),
  (pg_temp.id(33),pg_temp.id(3),'codex','ready','one@example.org');
insert into public.agent_worker_keys(worker_id,public_key)
  select pg_temp.id(n),pg_temp.key(n) from generate_series(3,17) n;
select throws_ok($$update public.agent_worker_keys set public_key = 'bad'$$,
  '23514',null,'invalid public key');
select throws_ok($$update public.agent_worker_keys set public_key = repeat('A',43)||'='$$,
  '23514',null,'all-zero public key');
select throws_ok($$select pg_temp.begin_transfer(18)$$,
  '22023',null,'target must have a key');
update public.agent_worker_keys set public_key = pg_temp.key(3) where worker_id = pg_temp.id(17);
select throws_ok($$select pg_temp.begin_transfer(17)$$,
  '22023',null,'cannot share to same key');
update public.workers set agents='[{"id":"codex","accounts":true}]' where id = pg_temp.id(16);
select throws_ok($$select pg_temp.begin_transfer(16)$$,
  '22023',null,'target must advertise transfer');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(31),
  pg_temp.id(5),true,pg_temp.id(31))$$,'22023',null,'no Claude OAuth transfer');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(30),
  pg_temp.id(5),true,pg_temp.id(33))$$,'22023',null,'same email on another identity is not a grant');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(32),
  pg_temp.id(5),true,pg_temp.id(32))$$,'22023',null,'signed-out source refused');
select is((select count(*) from public.agent_accounts),4::bigint,'invalid requests leave no targets');

create temp table fixture as
  select pg_temp.identity_of(30) as shared, pg_temp.begin_transfer(4) as target;
alter table fixture add column transfer uuid;
update fixture set transfer=pg_temp.transfer(4);
select is((select state from public.agent_accounts where id=(select target from fixture)),
  'signed_out','target waits for worker verification');
select ok((select t.user_id=pg_temp.id(1) and t.source_id=pg_temp.id(30)
  and t.identity_id=f.shared and t.target_id=f.target
  and t.source_key=pg_temp.key(3) and t.target_key=pg_temp.key(4)
  and t.expires_at between clock_timestamp()+interval '4 minutes' and clock_timestamp()+interval '5 minutes'
  and not t.delivered
  from public.agent_account_transfers t join fixture f on t.id=f.transfer),
  'the five-minute grant pins owner, identity, login IDs and keys');
select throws_ok('insert into public.agent_account_transfers default values',
  '42501',null,'no direct issue');
select throws_ok('update public.agent_account_transfers set expires_at=now()',
  '42501',null,'no direct extension');
select throws_ok('delete from public.agent_account_transfers',
  '42501',null,'no direct claim');
select is(public.take_agent_account_transfer(pg_temp.transfer(4)),null::text,'wait for delivery');
select ok(not public.deliver_agent_account_transfer(pg_temp.transfer(4), payload),reason)
  from (values (null::text,'null payload'),('abc','too short'),
    (repeat('x',96004),'oversized'),(repeat('!',64),'invalid encoding'),
    (repeat('a',53),'invalid padding'),(repeat('A',38)||'==','empty ciphertext'),
    (repeat('A',42)||'B=','noncanonical base64')) bad(payload,reason);

-- A different signed-in user knows the UUIDs, including the grant ID.
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000002';
select is_empty('select * from public.agent_identities','no other identities');
select is_empty('select * from public.agent_worker_keys','no other public keys');
select is_empty('select id from public.agent_account_transfers','no other transfers');
insert into public.workers(id,name,agents) values
  (pg_temp.id(19),'other','[{"id":"codex","accounts":true,"account_transfer":true}]');
insert into public.agent_accounts(id,worker_id,agent,state,email) values
  (pg_temp.id(34),pg_temp.id(19),'codex','ready','one@example.org');
select throws_ok($$insert into public.agent_worker_keys(worker_id,public_key)
  values (pg_temp.id(18),pg_temp.key(99))$$,'42501',null,'cannot register on foreign worker');
select throws_ok($$select public.set_agent_account_worker((select shared from fixture),
  pg_temp.id(19),true)$$,'42501',null,'cannot assign foreign identity');
select throws_ok($$select public.set_agent_account_worker(pg_temp.identity_of(34),
  pg_temp.id(4),true)$$,'42501',null,'cannot assign foreign worker');
select throws_ok($$select public.link_agent_account((select shared from fixture),
  pg_temp.id(34))$$,'42501',null,'cannot link foreign identity');
select throws_ok($$select public.link_agent_account(pg_temp.identity_of(34),
  pg_temp.id(30))$$,'42501',null,'cannot link foreign login');
select throws_ok($$insert into public.chats(worker_id,agent,account)
  values (pg_temp.id(3),'codex',pg_temp.id(30))$$,'23503',null,'no foreign account selection');
select ok(not public.deliver_agent_account_transfer((select transfer from fixture),pg_temp.key(1)),
  'cannot deliver across users');
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000001';
select ok(public.deliver_agent_account_transfer(pg_temp.transfer(4),pg_temp.key(1)),'delivery succeeds');
select ok((select delivered from public.agent_account_transfers where id=pg_temp.transfer(4)),
  'target discovers delivery without the envelope');
select throws_ok('select envelope from public.agent_account_transfers where id=pg_temp.transfer(4)',
  '42501',null,'owner cannot read ciphertext outside take');
select throws_ok('select * from public.agent_account_transfers',
  '42501',null,'wildcard discovery cannot expose ciphertext');
select ok(not public.deliver_agent_account_transfer(pg_temp.transfer(4),pg_temp.key(2)),'no overwrite');
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000002';
select is(public.take_agent_account_transfer((select transfer from fixture)),null::text,'no foreign claim');
set local request.jwt.claim.sub = 'fb111111-1111-4111-8111-000000000001';
select is(public.take_agent_account_transfer((select transfer from fixture)),pg_temp.key(1),'consume once');
select is(public.take_agent_account_transfer((select transfer from fixture)),null::text,'no replay');
select is_empty('select id from public.agent_account_transfers','consumed grant removed');
update public.agent_accounts set state='ready',email='one@example.org' where id=(select target from fixture);
select is((select state from public.agent_accounts where id=(select target from fixture)),
  'ready','worker can confirm verified sign-in');

select pg_temp.begin_transfer(n) from generate_series(5,13) n;
create temp table grants as select n, pg_temp.transfer(n) as id from generate_series(5,13) n;
select public.deliver_agent_account_transfer(id,pg_temp.key(n)) from grants where n <> 13;
update public.agent_worker_keys set public_key = pg_temp.key(42) where worker_id=pg_temp.id(5);
update public.agent_worker_keys set public_key = pg_temp.key(5) where worker_id=pg_temp.id(5);
select is(pg_temp.transfer(5),null::uuid,'key rotation revokes permanently');
delete from public.agent_worker_keys where worker_id=pg_temp.id(6);
select is(pg_temp.transfer(6),null::uuid,'key deletion revokes');
update public.agent_accounts set state='new' where worker_id=pg_temp.id(7);
select is(pg_temp.transfer(7),null::uuid,'local login supersedes delivery');
select public.set_agent_account_worker((select shared from fixture),pg_temp.id(8),false);
select is(pg_temp.transfer(8),null::uuid,'removal revokes');
update public.workers set agents='[]' where id=pg_temp.id(9);
select is(public.take_agent_account_transfer(pg_temp.transfer(9)),null::text,'capability rechecked');
select throws_ok('select envelope from public.agent_account_transfers where id=pg_temp.transfer(9)',
  '42501',null,'owner cannot bypass capability loss by reading the envelope directly');
reset role;
update public.agent_account_transfers set expires_at = clock_timestamp() - interval '1 minute'
  where id in (select id from grants where n in (10,13));
set local role authenticated;
select is(pg_temp.transfer(10),null::uuid,'expired grants disappear from owner reads');
select is(public.take_agent_account_transfer((select id from grants where n=10)),
  null::text,'expired delivery cannot be taken');
select ok(not public.deliver_agent_account_transfer((select id from grants where n=13),pg_temp.key(1)),
  'cannot deliver after expiry');
insert into public.agent_worker_keys (worker_id,user_id,public_key)
  values(pg_temp.id(3),pg_temp.id(1),pg_temp.key(3))
  on conflict (worker_id) do update set public_key=excluded.public_key;
select isnt(pg_temp.transfer(11),null::uuid,'same-key heartbeat preserves grants');
update public.agent_accounts set state='signed_out' where id=pg_temp.id(30);
select is_empty('select id from public.agent_account_transfers','source sign-out revokes all');
select is(public.take_agent_account_transfer((select id from grants where n=11)),null::text,
  'cannot claim a revoked grant');
set local role anon;
select throws_ok('select id from public.agent_account_transfers','42501',null,'no anonymous listing');
select throws_ok('select public.take_agent_account_transfer(null)','42501',null,'no anonymous claim');
select throws_ok('select public.deliver_agent_account_transfer(null,null)','42501',null,'no anonymous delivery');
select throws_ok('select public.set_agent_account_worker(null,null,true)','42501',null,'no anonymous grant');
select throws_ok('select public.link_agent_account(null,null)','42501',null,'no anonymous link');
reset role;
select * from finish();
rollback;
