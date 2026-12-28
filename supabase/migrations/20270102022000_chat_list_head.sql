-- A list refresh needs the current order and membership, but rarely needs
-- all 400 rows again. Stamp the exact projection, including changes that
-- don't move updated_at, such as a read, a pin, or the first pull request.
create function public.chat_list_head(p_known jsonb)
returns jsonb language sql stable security invoker set search_path = '' as $$
  with recent as materialized (
    select id, updated_at from public.chats
    order by updated_at desc, id limit 200
  ), older as (
    select c.id, c.updated_at from public.chats c
    where c.state not in ('ended', 'failed')
      and not exists (select 1 from recent r where r.id = c.id)
    order by c.updated_at desc, c.id limit 200
  ), head as (
    select * from recent union all select * from older
  ), shown as materialized (
    select h.id, h.updated_at, to_jsonb(fields) as body
    from head h join public.chats c on c.id = h.id
    cross join lateral (
      select c.id, c.worker_id, c.agent, c.title, c.model, c.effort, c.dir,
        c.permission, c.plugins, c.skills, c.rules, c.prompt, c.preface,
        c.task_uuid, c.state, c.note, c.cols, c.rows, c.session, c.created_at,
        c.updated_at, c.mode, c.usage, c.account, c.pinned_at, c.muted,
        c.carry_on, c.project_id, c.project->>'name' as project_name,
        c.project->>'colour' as project_colour, c.parent_id, c.context,
        c.notes, c.allow_sets, c.roles, c.read_seq, c.first_message_excerpt,
        case when exists (select 1 from public.chat_pulls p where p.chat_id = c.id)
          then jsonb_build_array(jsonb_build_object('chat_id', c.id))
          else '[]'::jsonb end as chat_pulls
    ) fields
  ), stamped as (
    select *, md5(body::text) as tag from shown
  )
  select jsonb_build_object('rows', coalesce(jsonb_agg(
    case when p_known->>id::text = tag then to_jsonb(id)
         else jsonb_build_object('tag', tag, 'row', body) end
    order by updated_at desc, id), '[]'::jsonb))
  from stamped;
$$;
revoke all on function public.chat_list_head(jsonb) from public, anon;
grant execute on function public.chat_list_head(jsonb) to authenticated;
