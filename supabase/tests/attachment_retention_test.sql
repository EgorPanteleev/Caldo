-- Storage's metadata work is simulated here. Production removes objects
-- through Storage, which also removes bytes from its backing store.
begin;
select plan(55);
set local storage.allow_delete_query = 'true';

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'retention-a@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'retention-b@caldo.invalid'),
  ('33333333-3333-4333-8333-333333333333', 'retention-shipped@caldo.invalid');

create function pg_temp.user_id(account integer) returns uuid language sql immutable as $$
  select case account when 1 then '11111111-1111-4111-8111-111111111111'::uuid
    when 3 then '33333333-3333-4333-8333-333333333333'::uuid
    else '22222222-2222-4222-8222-222222222222'::uuid end;
$$;

create function pg_temp.key(n int) returns text language sql immutable as $$
  select 'abc00000-0000-4000-8000-' || lpad(n::text, 12, '0');
$$;
create function pg_temp.path(account integer, n int) returns text language sql immutable as $$
  select pg_temp.user_id(account)::text || '/' || pg_temp.key(n);
$$;

create function pg_temp.act_as(account integer, session_key text default 'phone') returns void
language sql as $$
  select set_config('role', 'authenticated', true),
         set_config('request.jwt.claims', json_build_object(
           'sub', pg_temp.user_id(account), 'role', 'authenticated', 'session_id', session_key
         )::text, true);
$$;

create function pg_temp.as_service() returns void language sql as $$
  select set_config('role', 'service_role', true),
         set_config('request.jwt.claims', '{"role":"service_role"}', true);
$$;

create function pg_temp.task(n int) returns uuid language sql immutable as $$
  select ('cd000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create function pg_temp.files(keys int[]) returns jsonb language sql immutable as $$
  select coalesce(jsonb_agg(jsonb_build_object('file', pg_temp.key(n) || '/image.png')), '[]')
  from unnest(keys) n;
$$;

create function pg_temp.push(n int, at int, keys int[], gone boolean default false) returns int
language sql as $$
  select public.sync_push(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', pg_temp.task(n), 'updated_at', at, 'deleted', gone,
    'data', jsonb_build_object('title', 'Task', 'attachments', pg_temp.files(keys)::text)
  )));
$$;

create function pg_temp.remove(path text) returns integer language sql as $$
  with deleted as (
    delete from storage.objects where bucket_id = 'attachments' and name = path returning id
  )
  select count(*)::int from deleted;
$$;

create function pg_temp.candidates() returns text[] language sql as $$
  select coalesce(array_agg(name order by name), '{}') from public.attachment_cleanup_candidates();
$$;

select pg_temp.act_as(1);
select is(pg_temp.push(1, 10, array[1]), 1, 'a legacy writer names a file');
select is(pg_temp.push(2, 10, array[1]), 1, 'a second task can name the same file');
insert into storage.objects (bucket_id, name) values ('attachments', pg_temp.path(1, 1));
select throws_ok($$ select public.attachment_cleanup_candidates() $$, '42501', null,
  'an ordinary account cannot discover cleanup paths');
select is(pg_temp.push(1, 11, '{}'), 1, 'one of the two tasks detaches the file');
reset role;

select is(
  (select count(*)::int from caldo_attachment.detached where key = pg_temp.key(1)),
  0, 'the grace period starts only when the last live reference is gone');

select pg_temp.act_as(2);
select is(pg_temp.push(1, 20, array[1]), 1, 'another account can reference the same UUID in its folder');
insert into storage.objects (bucket_id, name) values ('attachments', pg_temp.path(2, 1));
select is(pg_temp.remove(pg_temp.path(1, 1)), 0, 'a different account cannot delete the first copy');
reset role;

select pg_temp.act_as(1, 'tablet');
select is(pg_temp.push(2, 12, '{}', true), 1, 'a task tombstone removes the last reference');
reset role;
select ok(
  (select since > clock_timestamp() - interval '1 minute'
   from caldo_attachment.detached where user_id = pg_temp.user_id(1) and key = pg_temp.key(1)),
  'the grace clock records the accepted detach, independent of client wall time');
select pg_temp.as_service();
select is(pg_temp.candidates(), '{}'::text[], 'an old object is protected during its fresh grace period');
select throws_ok($$ select pg_temp.remove(pg_temp.path(1, 1)) $$, '42501', null,
  'the Storage deletion guard also enforces grace');
reset role;

-- Make the first account's detach mature without advancing real time.
update caldo_attachment.detached set since = clock_timestamp() - interval '2 days'
where user_id = pg_temp.user_id(1) and key = pg_temp.key(1);
select pg_temp.as_service();
select is(pg_temp.candidates(), array[pg_temp.path(1, 1)],
  'only the first account has a candidate after grace');
reset role;

select pg_temp.act_as(1, 'stale-phone');
select is(pg_temp.push(2, 10, array[1]), 0, 'a losing older row cannot reattach a file');
reset role;
select pg_temp.as_service();
select is(pg_temp.candidates(), array[pg_temp.path(1, 1)], 'the failed writes leave the candidate intact');
reset role;

select pg_temp.act_as(1, 'tablet');
select ok((
  public.sync_push_task_edits(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks', 'uuid', pg_temp.task(1), 'edit', jsonb_build_object(
      'mutation_id', pg_temp.task(101), 'base_revision',
      (select seq from public.sync_pull(0) where uuid = pg_temp.task(1)),
      'deleted', false, 'fields', jsonb_build_object('attachments', pg_temp.files(array[1]))
    )
  ))) -> 0 ->> 'applied')::boolean, 'a newer revision reattaches after the sweep listed it');
reset role;
select pg_temp.as_service();
select throws_ok($$ select pg_temp.remove(pg_temp.path(1, 1)) $$, '42501', null,
  'a sweep must recheck after a concurrent reattach, even with its old result');
select is(pg_temp.candidates(), '{}'::text[], 'the completed reattach cancels the grace clock');
reset role;

select pg_temp.act_as(1);
select is(pg_temp.push(1, 20, '{}'), 1, 'a new detach restarts the grace period');
reset role;
select ok(
  (select since > clock_timestamp() - interval '1 minute'
   from caldo_attachment.detached where user_id = pg_temp.user_id(1) and key = pg_temp.key(1)),
  'the second detach cannot reuse the first detached timestamp');
update caldo_attachment.detached set since = clock_timestamp() - interval '2 days'
where user_id = pg_temp.user_id(1) and key = pg_temp.key(1);

select pg_temp.act_as(1);
select is(public.sync_push(jsonb_build_array(jsonb_build_object(
  'tbl','tasks', 'uuid', pg_temp.task(1), 'updated_at', 21,
  'data', '{"attachments":"[bad"}'::jsonb
))), 1, 'a legacy malformed attachment value still passes through sync');
reset role;
select pg_temp.as_service();
select is(pg_temp.candidates(), '{}'::text[], 'unreadable attachment lists fail closed for that account');
select throws_ok($$ select pg_temp.remove(pg_temp.path(1, 1)) $$, '42501', null,
  'a stale candidate also fails closed with unreadable references');
reset role;
select pg_temp.act_as(1);
select is(pg_temp.push(1, 22, '{}'), 1, 'a readable update clears the hold');
reset role;

select pg_temp.as_service();
savepoint failed_api_write;
select is(pg_temp.remove(pg_temp.path(1, 1)), 1, 'eligible metadata can be removed in the Storage transaction');
rollback to savepoint failed_api_write;
select is(pg_temp.candidates(), array[pg_temp.path(1, 1)], 'an aborted removal leaves the job eligible for retry');
select is(pg_temp.remove(pg_temp.path(1, 1)), 1, 'the retry may remove the file');
select is(pg_temp.remove(pg_temp.path(1, 1)), 0, 'retrying after success has no effect');
select is(pg_temp.candidates(), '{}'::text[], 'the removed object leaves the queue');
select throws_ok($$ select pg_temp.remove(pg_temp.path(2, 1)) $$, '42501', null,
  'the other account still has a live reference and its own copy');
reset role;

select pg_temp.act_as(1);
insert into storage.objects (bucket_id, name) values ('attachments', pg_temp.path(1, 1));
reset role;
select pg_temp.as_service();
select is(pg_temp.candidates(), '{}'::text[], 'a new upload under the same name starts its own grace');
select throws_ok($$ select pg_temp.remove(pg_temp.path(1, 1)) $$, '42501', null,
  'a late retry cannot remove the re-uploaded object');
reset role;

-- Model the original request passed to the trigger by Storage after its
-- authentication step. These inert strings are only used inside this SQL test.
create function pg_temp.storage_delete(account integer, session_key text,
    caller_role text default 'authenticated', proof text default null)
returns void language sql as $$
  select set_config('storage.operation', 'storage.object.delete_many', true),
    set_config('request.method', 'DELETE', true),
    set_config('request.headers', jsonb_strip_nulls(jsonb_build_object(
      'authorization', 'Bearer header.' || translate(encode(convert_to(jsonb_build_object(
        'sub', pg_temp.user_id(account), 'role', caller_role, 'session_id', session_key
      )::text, 'UTF8'), 'base64'), E'+/=\n', '-_') || '.signature',
      'x-caldo-account-deletion', proof
    ))::text, true);
$$;

select pg_temp.act_as(3, 'shipped-apk');
select is(pg_temp.push(3, 10, array[3]), 1, 'the shipped client syncs a task and attachment');
insert into storage.objects (bucket_id, name) values ('attachments', pg_temp.path(3, 3));
select pg_temp.storage_delete(3, 'shipped-apk');
select is(pg_temp.remove(pg_temp.path(1, 1)), 0, 'owner RLS still isolates shipped clients');
reset role;
select pg_temp.as_service();
select is(pg_temp.remove(pg_temp.path(3, 3)), 1, 'Storage removes the shipped client file on its ordinary bulk delete');
reset role;
select pg_temp.act_as(3, 'shipped-apk');
select lives_ok($$ select public.delete_account() $$, 'the shipped client finishes through delete_account');
reset role;
select is((select count(*)::int from auth.users where id = pg_temp.user_id(3)), 0,
  'the shipped client deletes an account that had cloud attachments');
set local request.headers = '{}';

select pg_temp.act_as(2, 'deleting-session');
do $$
begin
  perform set_config('caldo_test.deletion_proof', public.set_attachment_account_deletion(true), true);
end;
$$;
select matches(current_setting('caldo_test.deletion_proof'), '^[0-9a-f]{64}$',
  'confirming account deletion yields an opaque proof');
select throws_ok($$ insert into storage.objects (bucket_id, name)
  values ('attachments', pg_temp.path(2, 2)) $$, '55000', null,
  'new uploads cannot race account deletion');
reset role;

set local request.method = 'DELETE';
set local request.headers = '{}';
select is(caldo_attachment.deleting_account(pg_temp.user_id(2)), true,
  'the confirmed session has paused uploads');
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'an upload pause never grants the request an owner exception');
select pg_temp.storage_delete(2, 'deleting-session', 'service_role');
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'a service credential always uses retention, including on the bulk route');
select pg_temp.storage_delete(2, 'deleting-session', proof => 'invalid');
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'an invalid proof cannot use the legacy exception');
select pg_temp.storage_delete(2, 'deleting-session', proof => current_setting('caldo_test.deletion_proof'));
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(1), clock_timestamp()), false,
  'the proof grants no deletion authority for another account');
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), now() + interval '1 hour'), false,
  'the proof stops granting authority after it expires');
set local request.method = 'POST';
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'the proof is accepted only for DELETE requests');
set local request.method = 'DELETE';

set local storage.operation = '';
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'the owner exception requires the authenticated Storage route');
set local storage.operation = 'storage.object.delete_many';
select pg_temp.act_as(2, 'different-session');
select is(caldo_attachment.caller_delete_allowed(), false,
  'the authenticated policy also requires the session that confirmed deletion');
select throws_ok($$ select public.finish_attachment_account_deletion(current_setting('caldo_test.deletion_proof')) $$,
  '42501', null, 'the finalizer requires the session that confirmed deletion');
select pg_temp.storage_delete(2, 'different-session', proof => current_setting('caldo_test.deletion_proof'));
reset role;
select is(caldo_attachment.owner_delete_request(pg_temp.user_id(2), clock_timestamp()), false,
  'Storage keeps the session check when it elevates the write');
select pg_temp.storage_delete(2, 'deleting-session', proof => current_setting('caldo_test.deletion_proof'));
select pg_temp.act_as(2, 'deleting-session');
select is(caldo_attachment.caller_delete_allowed(), true,
  'the authenticated policy accepts the current session');
select throws_ok($$ select public.finish_attachment_account_deletion(current_setting('caldo_test.deletion_proof')) $$,
  '55000', null, 'the proof-based finalizer waits until cloud files are removed');
reset role;
select pg_temp.as_service();
select is(pg_temp.remove(pg_temp.path(2, 1)), 1, 'explicit deletion removes even a referenced file');
reset role;
select pg_temp.act_as(2, 'deleting-session');
select lives_ok($$ select public.finish_attachment_account_deletion(current_setting('caldo_test.deletion_proof')) $$,
  'the proof-based finalizer then deletes the account');
reset role;
select is((select count(*)::int from auth.users where id = pg_temp.user_id(2)), 0,
  'the explicit flow deletes the account');
select is((select count(*)::int from storage.objects where name = pg_temp.path(1, 1)), 1,
  'the other account keeps its own object');

select * from finish();
rollback;
