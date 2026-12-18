-- Older apps and workers still use chat_in. New workers claim its rows
-- through the inbox, then mark the boundary before contacting a program.
alter table public.workers add column inbox_run uuid;

alter table public.chat_in
  add column delivery_order bigint,
  add column delivery_owner uuid,
  add column delivery_started boolean not null default false,
  add column delivery_retry_at timestamptz,
  add column delivery_issue text;

create sequence public.chat_in_delivery_order;
update public.chat_in set delivery_order = id;
select setval('public.chat_in_delivery_order',
  greatest(coalesce((select max(id) from public.chat_in), 0), 1),
  exists(select 1 from public.chat_in));
alter table public.chat_in alter column delivery_order set not null;

create index chat_in_delivery_head on public.chat_in (chat_id, delivery_order)
  where delivery_issue is null;

create function public.chat_in_order()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  -- Identity values can be reserved before a transaction commits. Ordering
  -- within a chat is allocated under its transaction lock instead.
  perform pg_advisory_xact_lock(hashtextextended('chat-in:' || new.chat_id::text, 0));
  new.delivery_order := nextval('public.chat_in_delivery_order');
  return new;
end;
$$;
revoke all on function public.chat_in_order() from public;
create trigger chat_in_order before insert on public.chat_in
for each row execute function public.chat_in_order();

create function public.chat_inbox_open(p_worker uuid, p_run uuid)
returns boolean language sql set search_path = '' as $$
  with opened as (
    update public.workers set inbox_run = p_run
    where id = p_worker and user_id = auth.uid()
    returning id
  )
  select exists (select 1 from opened);
$$;

create function public.chat_inbox_check(p_worker uuid, p_run uuid)
returns void language plpgsql set search_path = '' as $$
begin
  perform 1 from public.workers
    where id = p_worker and user_id = auth.uid() and inbox_run = p_run
    for share;
  if not found then
    raise exception 'This worker no longer owns its chat inbox' using errcode = '55000';
  end if;
end;
$$;

create function public.chat_inbox_claim(p_worker uuid, p_run uuid, p_live uuid[])
returns setof public.chat_in language plpgsql set search_path = '' as $$
begin
  perform public.chat_inbox_check(p_worker, p_run);
  return query
    with heads as (
      select head.id
      from public.chats c
      cross join lateral (
        select i.id, i.delivery_order, i.delivery_retry_at
        from public.chat_in i
        where i.chat_id = c.id and i.delivery_issue is null
          and (c.id = any(p_live) or i.delivery_started
               or i.kind in ('start', 'mode', 'settings', 'size', 'stop'))
        order by i.delivery_order
        limit 1
      ) head
      where c.worker_id = p_worker and c.user_id = auth.uid()
        and c.state not in ('new', 'waiting')
        -- An earlier retry blocks later commands in the same live chat.
        and (head.delivery_retry_at is null or head.delivery_retry_at <= now())
      order by head.delivery_order
      limit 16
    )
    update public.chat_in i set delivery_owner = p_run
    from heads where i.id = heads.id
    returning i.*;
end;
$$;

create function public.chat_inbox_begin(p_worker uuid, p_run uuid, p_command bigint)
returns boolean language plpgsql set search_path = '' as $$
begin
  perform public.chat_inbox_check(p_worker, p_run);
  update public.chat_in i set delivery_started = true
  from public.chats c
  where i.id = p_command and i.chat_id = c.id and c.worker_id = p_worker
    and i.delivery_owner = p_run and not i.delivery_started and i.delivery_issue is null;
  return found;
end;
$$;

create function public.chat_inbox_finish(
  p_worker uuid, p_run uuid, p_command bigint, p_retry boolean, p_issue text
)
returns boolean language plpgsql set search_path = '' as $$
declare
  command public.chat_in;
begin
  perform public.chat_inbox_check(p_worker, p_run);
  select i.* into command from public.chat_in i join public.chats c on c.id = i.chat_id
  where i.id = p_command and c.worker_id = p_worker and i.delivery_owner = p_run
    and i.delivery_issue is null
  for update of i;
  if not found then return false; end if;
  if p_retry then
    -- A command may have reached a program once delivery_started is set.
    if command.delivery_started then return false; end if;
    update public.chat_in set delivery_owner = null,
      delivery_retry_at = now() + interval '2 seconds' where id = p_command;
  elsif p_issue is not null then
    -- Keep the original command and its outcome for recovery and display.
    update public.chat_in set delivery_owner = null, delivery_issue = p_issue
      where id = p_command;
    update public.chats set note = p_issue where id = command.chat_id;
  else
    delete from public.chat_in where id = p_command;
  end if;
  return true;
end;
$$;

create function public.chat_inbox_schedule(p_worker uuid, p_run uuid, p_live uuid[])
returns jsonb language plpgsql set search_path = '' as $$
declare
  coming timestamptz;
begin
  perform public.chat_inbox_check(p_worker, p_run);
  -- Taking a booking back and promoting it contend for the same row.
  -- Moving it and carrying across its metadata commit together.
  with due as (
    select l.id
    from public.chat_later l join public.chats c on c.id = l.chat_id
    where c.worker_id = p_worker and c.user_id = auth.uid()
      and c.state not in ('new', 'waiting') and c.id = any(p_live)
      and l.send_at <= now()
    order by l.send_at, l.id
    limit 32
    for update of l skip locked
  ), moved as (
    delete from public.chat_later l using due
    where l.id = due.id returning l.*
  )
  insert into public.chat_in (chat_id, user_id, kind, data, key, files, created_at)
  select m.chat_id, m.user_id, 'line', m.data, m.key, m.files, now()
  from moved m
  -- A worker on the compatibility path could have already copied it.
  where not exists (select 1 from public.chat_in i
    where i.chat_id = m.chat_id and i.key = m.key)
  order by m.send_at, m.id;

  select min(l.send_at) into coming
    from public.chat_later l join public.chats c on c.id = l.chat_id
    where c.worker_id = p_worker and c.user_id = auth.uid()
      and c.state not in ('new', 'waiting') and c.id = any(p_live);
  return jsonb_build_object('next_at', coming);
end;
$$;

revoke all on function public.chat_inbox_open(uuid, uuid),
  public.chat_inbox_check(uuid, uuid),
  public.chat_inbox_claim(uuid, uuid, uuid[]),
  public.chat_inbox_begin(uuid, uuid, bigint),
  public.chat_inbox_finish(uuid, uuid, bigint, boolean, text),
  public.chat_inbox_schedule(uuid, uuid, uuid[])
from public, anon;

grant execute on function public.chat_inbox_open(uuid, uuid),
  public.chat_inbox_check(uuid, uuid),
  public.chat_inbox_claim(uuid, uuid, uuid[]),
  public.chat_inbox_begin(uuid, uuid, bigint),
  public.chat_inbox_finish(uuid, uuid, bigint, boolean, text),
  public.chat_inbox_schedule(uuid, uuid, uuid[])
to authenticated;
