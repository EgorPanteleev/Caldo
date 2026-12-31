-- Short or common terms can stop after one page in transcript time order.
-- Selective terms can instead find candidates by substring, then sort them.
create extension if not exists pg_trgm with schema extensions;
create index chat_items_recent_messages on public.chat_items
  (user_id, at desc nulls last, chat_id desc, seq desc, id desc)
  where kind in ('user', 'text') and body->>'edit' is null;
create index chat_items_search on public.chat_items
  using gin ((body->>'text') extensions.gin_trgm_ops)
  where kind in ('user', 'text') and body->>'edit' is null;
create statistics public.chat_items_search_stats on (body->>'text'), (body->>'edit')
  from public.chat_items;
analyze public.chat_items;

-- RLS prevents an index scan on the regex expression. Check both owners
-- explicitly and plan for each literal, even after many calls in one session.
create function public.chat_message_search(
  p_query text, p_project uuid default null, p_after_at timestamptz default null,
  p_after_chat uuid default null, p_after_seq integer default null, p_after_id text default null
) returns jsonb language plpgsql stable security definer
set search_path = '' set plan_cache_mode = force_custom_plan as $$
declare
  me uuid := auth.uid();
  pattern text := '***=' || p_query;
begin
  if me is null or coalesce(p_query, '') = '' then return '[]'::jsonb; end if;
  return (
    with page as materialized (
      select i.id, i.seq, i.at, i.kind, i.chat_id, i.body->>'text' as message,
        jsonb_typeof(i.body->'sender') = 'object' as sent,
        jsonb_build_object('id', c.id, 'agent', c.agent, 'title', c.title,
          'first_message_excerpt', c.first_message_excerpt, 'project_id', c.project_id,
          'updated_at', c.updated_at) as chat
      from public.chat_items i join public.chats c on c.id = i.chat_id
      where i.user_id = me and c.user_id = me
        and (p_project is null or c.project_id = p_project)
        and i.kind in ('user', 'text') and i.body->>'edit' is null
        and i.body->>'text' ~* pattern
        and (p_after_chat is null
          or i.at < p_after_at
          or (i.at is null and p_after_at is not null)
          or (i.at is not distinct from p_after_at and
            (i.chat_id, i.seq, i.id) < (p_after_chat, p_after_seq, p_after_id)))
      order by i.at desc nulls last, i.chat_id desc, i.seq desc, i.id desc
      limit 31
    )
    -- The app opens the original by ID and sequence. Keep enough context
    -- for its highlight without sending whole transcripts or attachments.
    select coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'seq', seq, 'at', at, 'kind', kind, 'chats', chat,
      'body', jsonb_build_object(
        'sender', case when sent then '{}'::jsonb end,
        'text', case when length(message) <= 512 then message else
          substr(message, greatest(1, regexp_instr(message, pattern, 1, 1, 0, 'i') - 64),
                 256 + length(p_query)) end))
      order by at desc nulls last, chat_id desc, seq desc, id desc), '[]'::jsonb)
    from page
  );
end;
$$;
revoke all on function public.chat_message_search(text, uuid, timestamptz, uuid, integer, text) from public, anon;
grant execute on function public.chat_message_search(text, uuid, timestamptz, uuid, integer, text) to authenticated;
