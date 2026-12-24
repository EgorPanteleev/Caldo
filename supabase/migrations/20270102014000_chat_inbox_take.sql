-- One trip for pending terminal input. Acknowledgements and the next
-- claim share the transaction, so retrying a lost response never types
-- already started keys twice.
create function public.chat_inbox_take(
  p_worker uuid, p_run uuid, p_live uuid[], p_terminals uuid[], p_finished_keys bigint[]
) returns jsonb language plpgsql set search_path = '' as $$
declare
  schedule jsonb;
  commands jsonb := '[]'::jsonb;
  head public.chat_in;
  following public.chat_in;
  merged bigint[];
  started boolean;
begin
  schedule := public.chat_inbox_schedule(p_worker, p_run, p_live);
  -- schedule checks and locks the worker run. Only raw keys from this
  -- run may be acknowledged here. Other commands use chat_inbox_finish.
  if cardinality(p_finished_keys) > 0 then
    delete from public.chat_in i using public.chats c
      where i.id = any(p_finished_keys) and i.chat_id = c.id and c.worker_id = p_worker
        and i.kind = 'keys' and i.delivery_owner = p_run and i.delivery_started
        and i.delivery_issue is null;
  end if;

  for head in select * from public.chat_inbox_claim(p_worker, p_run, p_live) loop
    started := false;
    -- The worker only lists terminals ready to take bytes immediately.
    -- A previous handoff must be reported, even after a worker restart.
    if (head.kind = 'keys' or (head.kind = 'line' and head.files is null and head.sender is null))
        and not head.delivery_started
        and head.chat_id = any(p_terminals) and head.chat_id = any(p_live) then
      merged := '{}';
      -- Keep the exact byte stream on its first row. Never skip a control,
      -- another claim or a retry to reach later keystrokes. Leave room
      -- for tmux's hex encoding and argument framing.
      if head.kind = 'keys' and head.data is not null
          and head.sender is null and head.files is null then
        for following in
          select i.* from public.chat_in i
          where i.chat_id = head.chat_id and i.delivery_order > head.delivery_order
          order by i.delivery_order limit 31 for update
        loop
          exit when following.kind <> 'keys' or following.delivery_started or following.delivery_issue is not null
            or following.delivery_owner is not null or following.delivery_retry_at is not null
            or following.sender is not null or following.files is not null
            or following.data is null or octet_length(head.data) + octet_length(following.data) > 2048;
          head.data := head.data || following.data;
          merged := array_append(merged, following.id);
        end loop;
      end if;
      if cardinality(merged) > 0 then
        delete from public.chat_in where id = any(merged);
      end if;
      update public.chat_in set delivery_started = true, data = head.data where id = head.id;
      started := true;
    end if;
    -- delivery_started describes a prior attempt. terminal_started is true
    -- only on the response that acquired the right to send this input.
    commands := commands || jsonb_build_array(
      to_jsonb(head) || jsonb_build_object('terminal_started', started)
    );
  end loop;
  return schedule || jsonb_build_object('commands', commands);
end;
$$;

revoke all on function public.chat_inbox_take(uuid, uuid, uuid[], uuid[], bigint[])
  from public, anon;
grant execute on function public.chat_inbox_take(uuid, uuid, uuid[], uuid[], bigint[])
  to authenticated;
