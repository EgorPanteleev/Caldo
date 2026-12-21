begin;
select plan(3);

-- Dart reads the same fixture in test/wire_test.dart. Keep each array in
-- constraint order so PostgreSQL can compare the deparsed predicates.
create temporary view chat_wire_vocabulary as
select split_part(field, '.', 1) as table_name,
       split_part(field, '.', 2) as column_name,
       words
from jsonb_each($vocabulary$
{
  "chats.state": ["new", "waiting", "running", "asking", "idle", "finished",
                  "your_turn", "limited", "ended", "failed"],
  "chat_in.kind": ["keys", "line", "size", "stop", "start", "answer",
                   "interrupt", "mode", "settings", "clear", "picture",
                   "compact", "edit"],
  "chat_items.kind": ["user", "text", "thinking", "tool", "ask", "note"]
}
$vocabulary$::jsonb) as vocabulary(field, words);

-- Let the same PostgreSQL version parse the expected predicates.
do $$
declare
  contract record;
  members text;
begin
  for contract in select * from chat_wire_vocabulary loop
    select string_agg(quote_literal(word), ', ' order by position) into members
    from jsonb_array_elements_text(contract.words)
      with ordinality as items(word, position);
    execute format(
      'create temporary table %I (%I text check (%I in (%s)))',
      contract.table_name, contract.column_name, contract.column_name, members
    );
  end loop;
end
$$;

select is(
  (select pg_get_expr(conbin, conrelid) from pg_constraint
   where conrelid = format('public.%I', table_name)::regclass
     and contype = 'c' and convalidated
     and conname = concat(table_name, '_', column_name, '_check')),
  (select pg_get_expr(conbin, conrelid) from pg_constraint
   where conrelid = format('pg_temp.%I', table_name)::regclass and contype = 'c'),
  format('%s.%s accepts the shared vocabulary', table_name, column_name)
)
from chat_wire_vocabulary
order by table_name;

select * from finish();
rollback;
