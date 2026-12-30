-- Older children have no reliable creator history. Keep receipts outside
-- the API schemas so an app insert or edit cannot supply its own origin.
create schema caldo_subchats;
revoke all on schema caldo_subchats from public, anon, authenticated;
grant usage on schema caldo_subchats to authenticated;
create table caldo_subchats.created (
  chat_id uuid primary key references public.chats on delete cascade
);
alter table caldo_subchats.created enable row level security;
grant select, insert on caldo_subchats.created to authenticated;
create policy own_subchats on caldo_subchats.created to authenticated
  using (exists (select 1 from public.chats where id = chat_id and user_id = (select auth.uid())));

-- Keep the existing creation checks and caller's RLS in force. Save the
-- receipt in the same transaction, including calls from older workers.
alter function public.start_agent_subchat(uuid,text,uuid[],jsonb) set schema caldo_subchats;
create function public.start_agent_subchat(
  p_parent uuid, p_launch_permission text, p_launch_sets uuid[], p_child jsonb
) returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  made jsonb;
begin
  made := caldo_subchats.start_agent_subchat(p_parent, p_launch_permission, p_launch_sets, p_child);
  insert into caldo_subchats.created (chat_id) values ((made->>'id')::uuid);
  return made;
end;
$$;
revoke all on function public.start_agent_subchat(uuid,text,uuid[],jsonb) from public, anon;
grant execute on function public.start_agent_subchat(uuid,text,uuid[],jsonb) to authenticated;

create function public.delete_agent_subchat(
  p_parent uuid, p_child uuid, p_launch_permission text
) returns boolean language plpgsql security invoker set search_path = '' as $$
declare
  me uuid := auth.uid();
  reach text;
begin
  -- Match Reach.of and start_agent_subchat. Keep the parent locked through
  -- the cascade so a change of permission cannot authorize a stale caller.
  perform pg_advisory_xact_lock(hashtextextended('chat-project:' || me::text, 0));
  select case
    when permission in ('read','plan','read-only') then 'read'
    when permission in ('ask','manual','default','acceptEdits','untrusted','on-request') then 'ask'
    when permission in ('full','bypassPermissions','full-access') then 'full'
    else 'worktree' end into reach
  from public.chats where id = p_parent and user_id = me
    and state not in ('ended','failed') for update;
  if not found or p_launch_permission is distinct from reach then
    raise exception 'The calling chat is unavailable or its permission changed.' using errcode = '42501';
  end if;
  delete from public.chats where id = p_child and parent_id = p_parent
    and id <> p_parent and user_id = me and (reach = 'full' or exists (
      select 1 from caldo_subchats.created where chat_id = p_child
    ));
  return found;
end;
$$;
revoke all on function public.delete_agent_subchat(uuid,uuid,text) from public, anon;
grant execute on function public.delete_agent_subchat(uuid,uuid,text) to authenticated;
