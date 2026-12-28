begin;
select plan(14);
insert into auth.users (id, email) values
  ('11111111-1111-4111-8111-111111111111', 'one@caldo.invalid'),
  ('22222222-2222-4222-8222-222222222222', 'two@caldo.invalid');

insert into public.chats (id, user_id, agent, updated_at, state, project)
select lpad(i::text, 32, '0')::uuid, '11111111-1111-4111-8111-111111111111',
  'codex', '2025-01-01 00:00Z', case when i = 201 then 'ended' else 'idle' end,
  '{"name":"Work","colour":"blue","context":"long project snapshot"}'
from generate_series(1,402) i;
insert into public.chats (id,user_id,agent)
values ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','22222222-2222-4222-8222-222222222222','codex');

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"11111111-1111-4111-8111-111111111111","role":"authenticated"}', true);
create temporary table first_head as select public.chat_list_head('{}')->'rows' as rows;
select is(jsonb_array_length(rows), 400, 'two bounded pages') from first_head;
select is(rows#>>'{0,row,id}', lpad('1',32,'0')::uuid::text, 'first ID breaks ties') from first_head;
select is(rows#>>'{199,row,id}', lpad('200',32,'0')::uuid::text, 'recent boundary') from first_head;
select is(rows#>>'{200,row,id}', lpad('202',32,'0')::uuid::text, 'older active skips ended') from first_head;
select is(rows#>>'{399,row,id}', lpad('401',32,'0')::uuid::text, 'last active ID') from first_head;
select is(rows#>>'{0,row,project_name}', 'Work', 'includes project name') from first_head;
select ok(not ((rows#>'{0,row}') ? 'project'), 'no project snapshot') from first_head;
create temporary table known as
select jsonb_object_agg(item#>>'{row,id}', item->>'tag') as tags
from first_head, jsonb_array_elements(rows) item;
select is(jsonb_array_length(jsonb_path_query_array(public.chat_list_head(tags), '$.rows[*] ? (@.type() == "string")')), 400, 'only IDs on a repeated read') from known;
update public.chats set read_seq=42 where id=lpad('1',32,'0')::uuid;
insert into public.chat_pulls(repo,number,chat_id) values ('owner/repo',1,lpad('2',32,'0')::uuid);
delete from public.chats where id=lpad('3',32,'0')::uuid;
select is(public.chat_list_head(tags)#>>'{rows,0,row,read_seq}', '42', 'read position invalidates the row') from known;
select is(public.chat_list_head(tags)#>>'{rows,1,row,chat_pulls,0,chat_id}', lpad('2',32,'0')::uuid::text, 'pull marker invalidates the row') from known;
select is(public.chat_list_head(tags)#>>'{rows,2}', lpad('4',32,'0')::uuid::text, 'deleted ID disappears') from known;
update public.chats set project='{"name":"Moved","colour":"green"}'
where id=lpad('4',32,'0')::uuid;
select is(public.chat_list_head(tags)#>>'{rows,2,row,project_name}', 'Moved', 'a new project without an activity bump invalidates the row') from known;
select set_config('request.jwt.claims', '{"sub":"22222222-2222-4222-8222-222222222222","role":"authenticated"}', true);
select is(jsonb_array_length(public.chat_list_head('{}')->'rows'), 1, 'other users see only their own rows');
reset role;
select function_privs_are('public','chat_list_head',array['jsonb'],'anon',array[]::text[],'anonymous reads forbidden');
select * from finish();
rollback;
