-- Run with psql against a disposable local database at 20270102025000.
-- Exercise the real backfill and roll back both the data and schema.
\set ON_ERROR_STOP on
begin;
create function pg_temp.id(n int) returns uuid language sql immutable as $$
  select ('fc111111-1111-4111-8111-' || lpad(n::text, 12, '0'))::uuid
$$;
insert into auth.users(id) values (pg_temp.id(1));
set local role authenticated;
set local request.jwt.claim.sub = 'fc111111-1111-4111-8111-000000000001';
insert into public.workers(id,name,agents)
  select pg_temp.id(n),'worker ' || n,'[{"id":"codex","accounts":true}]'::jsonb
    from generate_series(2,8) n;
insert into public.agent_accounts(id,worker_id,agent,state,email,plan,usage)
  select pg_temp.id(n+10),pg_temp.id(n),'codex',state,'one@example.org','Pro','{"a":1}'::jsonb
    from (values (2,'new'),(3,'signing_in'),(4,'signed_out'),(5,'failed'),
                 (6,'ready'),(7,'ready')) logins(n,state);
insert into public.chats(worker_id,agent,account)
  select worker_id,agent,id from public.agent_accounts;
reset role;

\ir ../migrations/20270102026000_agent_identities.sql

set local role authenticated;
do $$
declare
  login public.agent_accounts;
begin
  if (select count(distinct identity_id) from public.agent_accounts) <> 6 or
     (select count(*) from public.chats c join public.agent_accounts a on a.id=c.account
       where c.worker_id=a.worker_id and a.email='one@example.org' and a.plan='Pro'
         and a.usage='{"a":1}') <> 6 then
    raise exception 'Backfill merged identities or changed login and chat data';
  end if;
  if (select count(*) from public.agent_accounts a join public.agent_identities i
        on i.id=a.identity_id where a.state='ready' and i.email=a.email and i.plan=a.plan) <> 2 then
    raise exception 'Ready profiles were lost';
  end if;
  for login in select * from public.agent_accounts where state <> 'ready' loop
    if exists (select 1 from public.agent_identities where id=login.identity_id
               and (email is not null or plan is not null)) then
      raise exception 'Unverified % profile was copied', login.state;
    end if;
    begin
      perform public.set_agent_account_worker(login.identity_id,pg_temp.id(8),true);
      raise exception 'Unverified % login was shared', login.state;
    exception when invalid_parameter_value then null;
    end;
    begin
      perform public.link_agent_account(login.identity_id,pg_temp.id(16));
      raise exception 'Unverified % identity accepted a link', login.state;
    exception when invalid_parameter_value then null;
    end;
    update public.agent_accounts set state='ready',email='one@example.org',plan='Team'
      where id=login.id;
    if not exists (select 1 from public.agent_identities where id=login.identity_id
                   and email='one@example.org' and plan='Team') then
      raise exception 'First verified sign-in failed to populate the profile';
    end if;
    perform public.set_agent_account_worker(login.identity_id,pg_temp.id(8),true);
    perform public.link_agent_account(login.identity_id,pg_temp.id(16));
  end loop;
end $$;
rollback;
