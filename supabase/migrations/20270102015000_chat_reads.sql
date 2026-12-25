-- A read is not activity. chats_touch leaves updated_at alone and the
-- existing owner-only chat subscription carries the new position.
alter table public.chats add column read_seq integer not null default -1
  check (read_seq >= -1);

-- Before the first explicit read, count from the same time even on a
-- freshly installed device. Keep the first device's existing baseline.
create table public.chat_read_starts (
  user_id uuid primary key references auth.users (id) on delete cascade,
  since timestamptz not null
);
alter table public.chat_read_starts enable row level security;
create policy "own read start" on public.chat_read_starts for select
  to authenticated using (user_id = (select auth.uid()));
create policy "start counting" on public.chat_read_starts for insert
  to authenticated with check (user_id = (select auth.uid()));
grant select, insert on public.chat_read_starts to authenticated;

create function public.sync_chat_reads(p_user uuid, p_since timestamptz, p_reads jsonb)
returns jsonb language plpgsql security invoker set search_path = '' as $$
declare
  started timestamptz;
  positions jsonb;
  mark record;
begin
  if p_user is distinct from auth.uid() or p_user is null
      or jsonb_typeof(p_reads) is distinct from 'array'
      or jsonb_array_length(p_reads) > 100 then
    raise exception 'Invalid chat reads' using errcode = '22023';
  end if;

  select since into started from public.chat_read_starts where user_id = p_user;
  if not found then
    insert into public.chat_read_starts values (p_user, least(p_since, now()))
      on conflict do nothing;
    select since into started from public.chat_read_starts where user_id = p_user;
  end if;

  -- Lock in a consistent order when two devices import their old positions.
  for mark in
    select c.id, max(r.seq) as seq
    from jsonb_to_recordset(p_reads) r(chat_id uuid, seq integer)
    join public.chats c on c.id = r.chat_id and c.user_id = p_user
    where r.seq > c.read_seq
    group by c.id order by c.id
  loop
    update public.chats set read_seq = mark.seq
      where id = mark.id and user_id = p_user
        and read_seq < mark.seq;
  end loop;

  select jsonb_object_agg(c.id, c.read_seq) into positions
    from jsonb_to_recordset(p_reads) r(chat_id uuid)
    join public.chats c on c.id = r.chat_id and c.user_id = p_user;
  return jsonb_build_object('since', started, 'reads', coalesce(positions, '{}'));
end;
$$;

revoke all on function public.sync_chat_reads(uuid, timestamptz, jsonb) from public, anon;
grant execute on function public.sync_chat_reads(uuid, timestamptz, jsonb) to authenticated;
