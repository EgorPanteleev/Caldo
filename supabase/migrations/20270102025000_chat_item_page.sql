-- A transcript can change in place without moving seq or at. Revalidate
-- the whole displayed row, including reaction removals and tombstones.
create function public.chat_item_page(
  p_chat uuid, p_from integer, p_limit integer, p_known jsonb,
  p_after_id text default null
) returns jsonb language sql stable security invoker set search_path = '' as $$
  with page as materialized (
    -- Separate scans let the index serve both the opening page (newest
    -- first) and catch-up (oldest first), even for a long transcript.
    (select id, seq, kind, body, at, reaction, reaction_version
     from public.chat_items
     where p_from is null and chat_id = p_chat
     order by seq desc, id desc
     limit greatest(0, least(p_limit, 30)))
    union all
    (select id, seq, kind, body, at, reaction, reaction_version
     from public.chat_items
     where p_from is not null and chat_id = p_chat and seq >= p_from
       and (p_after_id is null or seq > p_from or id > p_after_id)
     order by seq, id
     limit greatest(0, least(p_limit, 500)))
  ), stamped as (
    select id, seq, to_jsonb(page) as item, md5(to_jsonb(page)::text) as tag
    from page
  )
  select jsonb_build_object('rows', coalesce(jsonb_agg(
    case when p_known->>id = tag then to_jsonb(id)
         else jsonb_build_object('tag', tag, 'row', item) end
    order by case when p_from is null then seq end desc,
             case when p_from is null then id end desc, seq, id
  ), '[]'::jsonb)) from stamped;
$$;
revoke all on function public.chat_item_page(uuid, integer, integer, jsonb, text) from public, anon;
grant execute on function public.chat_item_page(uuid, integer, integer, jsonb, text) to authenticated;
