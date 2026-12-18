begin;
select plan(13);

insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'a+revisions@caldo.test'),
  ('22222222-2222-4222-8222-222222222222', 'b+revisions@caldo.test');

create function pg_temp.edit(mutation int, base bigint, patch jsonb, gone boolean default false)
returns jsonb language sql as $$
  select public.sync_push_task_edits(jsonb_build_array(jsonb_build_object(
    'tbl', 'tasks',
    'uuid', 'aaaaaaaa-0000-4000-8000-000000000001',
    'edit', jsonb_build_object(
      'mutation_id', 'bbbbbbbb-0000-4000-8000-' || lpad(mutation::text, 12, '0'),
      'base_revision', base, 'fields', patch, 'deleted', gone
    )
  ))) -> 0;
$$;

set local role authenticated;
select set_config('request.jwt.claims',
  '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);
select public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
  "updated_at":4000000000000,"data":{"title":"Original","future_key":42}}]');
create temp table base as select seq from public.sync_pull(0);

create temp table first as
  select pg_temp.edit(1, (select seq from base), '{"title":"First"}') as ack;
select ok(
  (select (ack ->> 'accepted_revision')::bigint from first) > (select seq from base),
  'the acknowledgement gives the assigned server revision');
select ok(
  (select updated_at from public.sync_pull(0)) > 4000000000000,
  'an edit ignores clock skew and legacy readers still see a new stamp');

select pg_temp.edit(2, (select seq from base), '{"notes":"New notes"}');
select is(
  (select data from public.sync_pull(0)),
  '{"title":"First","notes":"New notes","future_key":42}'::jsonb,
  'disjoint edits from one base merge and preserve an unknown field');
select pg_temp.edit(3, (select seq from base), '{"title":"Winner"}');
select is(
  (select data ->> 'title' from public.sync_pull(0)), 'Winner',
  'overlapping fields follow server commit order');
create temp table before_retry as select seq from public.sync_pull(0);
create temp table retry as
  select pg_temp.edit(1, (select seq from base), '{"title":"First"}') as ack;
select is(
  (select ack ->> 'accepted_revision' from retry),
  (select ack ->> 'accepted_revision' from first),
  'a retry returns the original accepted revision');
select is(
  (select seq from public.sync_pull(0)), (select seq from before_retry),
  'a retry never emits a second write');
select is(
  (select ack #>> '{row,data,title}' from retry), 'Winner',
  'the retry also returns the current authoritative row');

select is(
  public.sync_push('[{"tbl":"tasks","uuid":"aaaaaaaa-0000-4000-8000-000000000001",
    "updated_at":4000000001000,"data":{"title":"Old client"}}]'),
  1, 'legacy writes still work after an edit');
select pg_temp.edit(4, (select seq from base), '{}', true);
create temp table deleted as select seq from public.sync_pull(0) where deleted;
select is(
  (pg_temp.edit(5, (select seq from base), '{"title":"Stale"}') ->> 'applied')::boolean,
  false, 'a stale patch cannot resurrect a tombstone');
select is(
  (pg_temp.edit(6, (select seq from deleted), '{"title":"Restored"}') ->> 'applied')::boolean,
  true, 'explicit restore can name the current tombstone revision');

select set_config('request.jwt.claims',
  '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}', true);
select throws_ok(
  $$select pg_temp.edit(1, 1, '{"title":"Foreign"}')$$,
  '22023', 'unknown task revision', 'receipts and rows are scoped to one owner');
select throws_ok(
  $$select * from public.task_sync_receipts$$,
  '42501', null, 'authenticated clients cannot read the receipts table');
reset role;
set local role anon;
select throws_ok(
  $$select public.sync_push_task_edits('[]')$$,
  '42501', null, 'the anonymous key cannot push task edits');
reset role;

select * from finish();
rollback;
