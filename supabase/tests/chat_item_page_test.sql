begin;
select plan(14);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');
insert into public.chats (id, user_id, agent)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','11111111-1111-4111-8111-111111111111','codex');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);
insert into public.chat_items (chat_id, id, seq, kind, body)
select 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'm'||i, i, 'text', jsonb_build_object('text', repeat('a', 1000))
from generate_series(0,500) i;
insert into public.chat_items (chat_id, id, seq, kind, body)
values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','other', 499, 'text', '{"text":"same position"}');

create function pg_temp.page(start_at int, n int, known jsonb default '{}', after_id text default null)
returns jsonb language sql as $$
  select public.chat_item_page('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', start_at, n, known, after_id)->'rows'
$$;
create temporary table first_page as select pg_temp.page(null, 16) as rows;
select is(jsonb_array_length(rows), 16, 'opening limit') from first_page;
select is(rows#>>'{0,row,id}', 'm500', 'newest first') from first_page;
select is(jsonb_array_length(pg_temp.page(null,1000)), 30, 'bounded opening');
select is(jsonb_array_length(pg_temp.page(0,1000)), 500, 'bounded catch-up');
select is(pg_temp.page(499,1)#>>'{0,row,id}', 'm499', 'inclusive lower bound');
select is(pg_temp.page(499,1,'{}','m499')#>>'{0,row,id}', 'other', 'resume inside a repeated position');
create temporary table saved as
select jsonb_object_agg(i#>>'{row,id}', i->>'tag') as tags from first_page, jsonb_array_elements(rows) i;
select is(pg_temp.page(499,16,tags), '["m499","other","m500"]'::jsonb, 'unchanged rows in server order') from saved;
update public.chat_items set body='{"text":"edited"}' where id='m499';
update public.chat_items set reaction='👍' where id='other';
update public.chat_items set reaction=null where id='other';
update public.chat_items set kind='note', body='{"deleted":true}' where id='m500';
select is(pg_temp.page(499,16,tags)#>>'{0,row,body,text}', 'edited', 'edits keep the same sequence') from saved;
select is(pg_temp.page(499,16,tags)#>>'{1,row,reaction_version}', '2', 'reaction removed') from saved;
select is(pg_temp.page(499,16,tags)#>>'{2,row,body,deleted}', 'true', 'tombstone replaces old message') from saved;
select is(pg_temp.page(501,500), '[]'::jsonb, 'caught up');
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}', true);
select is(pg_temp.page(null,16), '[]'::jsonb, 'private opening');
select is(pg_temp.page(0,500), '[]'::jsonb, 'private catch-up');
reset role;
select function_privs_are('public','chat_item_page',array['uuid','integer','integer','jsonb','text'],'anon',array[]::text[],'anonymous reads forbidden');
select * from finish();
rollback;
