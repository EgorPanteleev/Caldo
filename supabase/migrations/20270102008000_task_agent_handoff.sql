-- A task assignment uses the chat ID allocated on the sending device.
-- Keep its decision even when the response is lost or the chat is deleted.
create table public.task_agent_handoffs (
  user_id uuid not null references auth.users (id) on delete cascade,
  id uuid not null,
  task_uuid uuid not null,
  ordered bigint generated always as identity,
  recorded_at timestamptz not null default clock_timestamp(),
  accepted boolean not null,
  cancelled boolean not null,
  completed_at bigint,
  tick_mark text,
  legacy boolean not null default false,
  primary key (user_id, id)
);
alter table public.task_agent_handoffs enable row level security;
revoke all on public.task_agent_handoffs from public, anon, authenticated;
create index task_agent_latest on public.task_agent_handoffs
  (user_id, task_uuid, ordered desc) where accepted;

-- Older apps assign a task through a normal chat insert. Give that
-- assignment the same ordering as a managed handoff.
create function public.remember_legacy_task_assignment()
returns trigger language plpgsql security definer set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtextextended(new.user_id::text, 0));
  insert into public.task_agent_handoffs
    (user_id, id, task_uuid, accepted, cancelled, legacy)
    values (new.user_id, new.id, new.task_uuid, true, false, true)
    on conflict (user_id, id) do nothing;
  return new;
end
$$;

create trigger task_assignment_order after insert on public.chats
  for each row when (new.task_uuid is not null and new.state in ('new', 'waiting'))
  execute function public.remember_legacy_task_assignment();

-- Chats that predate the migration also get report receipts. Recording a
-- report from such a chat does not create a new assignment.
create table public.task_agent_report_receipts (
  user_id uuid not null references auth.users (id) on delete cascade,
  chat_id uuid not null,
  report_id uuid not null,
  reviewed boolean not null,
  primary key (user_id, chat_id, report_id)
);
alter table public.task_agent_report_receipts enable row level security;
revoke all on public.task_agent_report_receipts from public, anon, authenticated;

-- Edits and rescheduling during a wait are welcome. A new completion,
-- including one made by an older device without changing tick_mark, ends it.
create function public.task_agent_open(
  task public.sync_rows, completed bigint, mark text
)
returns boolean language sql immutable set search_path = ''
as $$
  select task.uuid is not null and not task.deleted
    and coalesce(task.data ->> 'done', '0') = '0'
    and (task.data ->> 'completed_at') is not distinct from completed::text
    and (task.data ->> 'tick_mark') is not distinct from mark
$$;

-- Record the decision, create the chat and mark the task in one transaction
-- under the same per-account lock as both old and revised task sync.
create function public.dispatch_task_chat(
  p_chat jsonb, p_label text, p_completed_at bigint,
  p_tick_mark text, p_reopen_mark text, p_cancel boolean, p_remove boolean default false
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  draft public.chats%rowtype;
  prior public.task_agent_handoffs%rowtype;
  task public.sync_rows%rowtype;
  patch jsonb;
  tick uuid;
  made jsonb;
  waiting boolean;
  can_send boolean;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  draft := jsonb_populate_record(null::public.chats, p_chat);
  if draft.id is null or draft.task_uuid is null or p_cancel is null then
    raise exception 'invalid task dispatch' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  select * into prior from public.task_agent_handoffs
    where user_id = me and id = draft.id;
  if prior.id is not null and prior.task_uuid <> draft.task_uuid then
    raise exception 'chat already belongs to another task' using errcode = '22023';
  end if;
  if p_cancel then
    insert into public.task_agent_handoffs
      (user_id, id, task_uuid, accepted, cancelled)
      values (me, draft.id, draft.task_uuid, false, true)
      on conflict (user_id, id) do update set cancelled = true;
    if p_remove and prior.accepted then
      -- A cancellation can follow a lost create reply. Clear the status
      -- only while this still owns the waiting task and has not started.
      if exists (select 1 from public.chats where id = draft.id and user_id = me
          and state in ('new', 'waiting')) and not exists (
        select 1 from public.task_agent_handoffs later where later.user_id = me
          and later.task_uuid = prior.task_uuid and later.accepted
          and later.ordered > prior.ordered
      ) then
        select * into task from public.sync_rows
          where user_id = me and tbl = 'tasks' and uuid = prior.task_uuid;
        if public.task_agent_open(task, prior.completed_at, prior.tick_mark)
          and task.data ->> 'agent_state' = 'waiting' then
          perform public.sync_task_transition(task.seq, jsonb_build_object(
            'tbl', 'tasks', 'uuid', task.uuid,
            'data', jsonb_build_object('agent', null, 'agent_state', null)
          ));
        end if;
      end if;
      delete from public.chats where id = draft.id and user_id = me;
    elsif prior.accepted then
      -- A task change cancels a queued start, but keeps any transcript.
      update public.chats set state = 'ended',
        note = 'Its task was completed or deleted before it started.'
        where id = draft.id and user_id = me and state in ('new', 'waiting');
      select to_jsonb(c) into made from public.chats c
        where c.id = draft.id and c.user_id = me;
    end if;
    return made;
  end if;
  if prior.id is not null then
    if prior.accepted and not prior.cancelled then
      select to_jsonb(c) into made from public.chats c
        where c.id = draft.id and c.user_id = me;
    end if;
    return made;
  end if;

  select * into task from public.sync_rows
    where user_id = me and tbl = 'tasks' and uuid = draft.task_uuid;
  if p_reopen_mark is null then
    can_send := public.task_agent_open(task, p_completed_at, p_tick_mark);
  else
    can_send := task.uuid is not null and not task.deleted
      and task.data ->> 'done' = '1'
      and (task.data ->> 'completed_at') is not distinct from p_completed_at::text
      and (task.data ->> 'tick_mark') is not distinct from p_tick_mark;
  end if;
  can_send := coalesce(can_send, false);
  insert into public.task_agent_handoffs
    (user_id, id, task_uuid, accepted, cancelled, completed_at, tick_mark)
    values (me, draft.id, draft.task_uuid, can_send, not can_send,
      case when p_reopen_mark is null then p_completed_at end,
      coalesce(p_reopen_mark, p_tick_mark));
  if not can_send then return null; end if;
  if draft.worker_id is null or not exists (
    select 1 from public.workers w where w.id = draft.worker_id and w.user_id = me
  ) then
    raise exception 'worker is unavailable' using errcode = '22023';
  end if;
  if draft.project_id is not null and not exists (
    select 1 from public.agent_projects p where p.id = draft.project_id and p.user_id = me
  ) then
    raise exception 'project is unavailable' using errcode = '22023';
  end if;
  if draft.account is not null and not exists (
    select 1 from public.agent_accounts a where a.id = draft.account
      and a.user_id = me and a.worker_id = draft.worker_id and a.agent = draft.agent
  ) then
    raise exception 'agent account is unavailable' using errcode = '22023';
  end if;
  waiting := coalesce(draft.state, 'new') = 'waiting'
    or coalesce((p_chat ->> 'wait_for_task_date')::boolean, false);
  insert into public.chats (
    id, user_id, worker_id, agent, title, mode, model, effort, dir, workspace,
    project_id, project, permission, plugins, skills, rules, allow_sets, roles,
    prompt, task_uuid, state, preface, account, language, cols, rows
  ) values (
    draft.id, me, draft.worker_id, draft.agent,
    coalesce(task.data ->> 'title', draft.title, ''), coalesce(draft.mode, 'terminal'),
    draft.model, draft.effort, draft.dir, draft.workspace, draft.project_id, draft.project,
    draft.permission, draft.plugins, coalesce(draft.skills, '[]'),
    coalesce(draft.rules, '[]'), coalesce(draft.allow_sets, '{}'),
    coalesce(draft.roles, '{}'), coalesce(draft.prompt, ''), draft.task_uuid,
    case when waiting then 'waiting' else 'new' end, draft.preface,
    draft.account, draft.language, coalesce(draft.cols, 80), coalesce(draft.rows, 24)
  ) returning to_jsonb(chats) into made;

  patch := jsonb_build_object('agent', p_label, 'agent_state', 'waiting');
  if p_reopen_mark is not null then
    select uuid into tick from public.sync_rows
      where user_id = me and tbl = 'completions' and not deleted
        and data ->> 'task_uuid' = draft.task_uuid::text
        and data ->> 'done_at' = p_completed_at::text
      order by (uuid::text = p_tick_mark) desc nulls last, seq desc limit 1;
    patch := patch || jsonb_build_object(
      'done', 0, 'completed_at', null, 'tick_mark', p_reopen_mark,
      'started_at', case when not waiting then
        floor(extract(epoch from clock_timestamp()) * 1000)::bigint end
    );
  elsif not waiting and task.data ->> 'started_at' is null then
    patch := patch || jsonb_build_object(
      'started_at', floor(extract(epoch from clock_timestamp()) * 1000)::bigint
    );
  end if;
  perform public.sync_task_transition(
    task.seq, jsonb_build_object('tbl', 'tasks', 'uuid', task.uuid, 'data', patch),
    case when tick is not null then
      jsonb_build_object('tbl', 'completions', 'uuid', tick, 'deleted', true)
    end
  );
  return made;
end
$$;

-- Pre-migration chats have no assignment number. Compare their creation
-- time to later receipts, including receipts for chats since deleted.
create function public.task_agent_has_replacement(chat public.chats, assignment bigint)
returns boolean language sql stable set search_path = ''
as $$
  select exists (
    select 1 from public.task_agent_handoffs later
    where later.user_id = chat.user_id and later.task_uuid = chat.task_uuid
      and later.accepted and case when assignment is null
        then later.recorded_at > chat.created_at
        else later.ordered > assignment
      end
  )
$$;

-- This supplements the worker's existing optimistic claim. A waiting task
-- may have been completed, deleted, or superseded since it was assigned.
-- Return the existing answer shape, including for chats from older apps.
create function public.claim_task_chat(
  p_chat uuid, p_worker uuid, p_from text,
  p_task_revision bigint default null, p_mode text default null
)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  handoff public.task_agent_handoffs%rowtype;
  task public.sync_rows%rowtype;
  pending public.chats%rowtype;
  claimed jsonb;
  check_due_snapshot boolean := p_from = 'waiting' and p_task_revision is not null;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  if p_from not in ('new', 'waiting') or p_from is null then
    raise exception 'invalid task chat state' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  select * into pending from public.chats
    where id = p_chat and user_id = me and worker_id = p_worker and state = p_from
      and (p_mode is null or mode = p_mode);
  if not found then return null; end if;

  select * into handoff from public.task_agent_handoffs
    where user_id = me and id = p_chat;
  if handoff.legacy is false or check_due_snapshot then
    select * into task from public.sync_rows
      where user_id = me and tbl = 'tasks'
        and uuid = coalesce(handoff.task_uuid, pending.task_uuid);
  end if;
  if public.task_agent_has_replacement(pending, handoff.ordered)
    or handoff.cancelled
    or (handoff.legacy is false and not public.task_agent_open(
      task, handoff.completed_at, handoff.tick_mark
    )) then
    update public.chats set state = 'ended',
      note = 'Its task was completed, deleted or reassigned before it started.'
      where id = p_chat and user_id = me and worker_id = p_worker and state = p_from
      and (p_mode is null or mode = p_mode);
    return null;
  end if;
  -- A deferred start uses the worker's due snapshot for every assignment.
  -- If the task moved or disappeared, let the worker check again.
  if check_due_snapshot and (task.deleted or task.seq is distinct from p_task_revision) then
    return null;
  end if;
  update public.chats c set state = 'running'
    where c.id = p_chat and c.user_id = me and c.worker_id = p_worker
      and c.state = p_from and (p_mode is null or c.mode = p_mode)
    returning to_jsonb(c) into claimed;
  if claimed is not null and handoff.legacy is false and task.uuid is not null then
    return claimed || jsonb_build_object('handoff_task', task.data);
  end if;
  return claimed;
end
$$;

-- A durable worker report is separate from the chat transcript. The first
-- answer wins, even if the worker has to send its receipt again.
create function public.report_task_chat(
  p_chat uuid, p_worker uuid, p_report uuid, p_state text, p_note text
)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  me uuid := auth.uid();
  handoff public.task_agent_handoffs%rowtype;
  task public.sync_rows%rowtype;
  patch jsonb;
  chat public.chats%rowtype;
begin
  if me is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  if p_report is null or p_state is null
    or p_state not in ('working', 'asking', 'review', 'failed') then
    raise exception 'invalid task chat report' using errcode = '22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(me::text, 0));
  select * into chat from public.chats
    where id = p_chat and user_id = me and worker_id = p_worker;
  if not found then return true; end if;

  select * into handoff from public.task_agent_handoffs
    where user_id = me and id = p_chat;
  if handoff.cancelled or public.task_agent_has_replacement(chat, handoff.ordered) then
    return true;
  end if;

  select * into task from public.sync_rows where user_id = me and tbl = 'tasks'
    and uuid = coalesce(handoff.task_uuid, chat.task_uuid);
  -- The old assignment has no occurrence snapshot. Keep its original
  -- open-task guard and use the exact occurrence for managed handoffs.
  if task.uuid is null or task.deleted or coalesce(task.data ->> 'done', '0') <> '0'
    or (handoff.legacy is false
      and not public.task_agent_open(task, handoff.completed_at, handoff.tick_mark)) then
    return true;
  end if;

  if exists (
    select 1 from public.task_agent_report_receipts
    where user_id = me and chat_id = p_chat and reviewed
  ) then return true; end if;
  insert into public.task_agent_report_receipts
    (user_id, chat_id, report_id, reviewed)
    values (me, p_chat, p_report, p_state = 'review')
    on conflict do nothing;
  if not found then return true; end if;

  patch := jsonb_build_object('agent_state', p_state);
  if p_state = 'working' and task.data ->> 'started_at' is null then
    patch := patch || jsonb_build_object(
      'started_at', floor(extract(epoch from clock_timestamp()) * 1000)::bigint
    );
  end if;
  if nullif(btrim(p_note), '') is not null then
    patch := patch || jsonb_build_object('notes', concat_ws(E'\n\n',
      nullif(task.data ->> 'notes', ''), left(p_note, 6300)));
  end if;
  perform public.sync_task_transition(
    task.seq, jsonb_build_object('tbl', 'tasks', 'uuid', task.uuid, 'data', patch)
  );
  return true;
end
$$;

revoke execute on function public.remember_legacy_task_assignment(),
  public.task_agent_open(public.sync_rows, bigint, text),
  public.task_agent_has_replacement(public.chats, bigint),
  public.dispatch_task_chat(jsonb, text, bigint, text, text, boolean, boolean),
  public.claim_task_chat(uuid, uuid, text, bigint, text),
  public.report_task_chat(uuid, uuid, uuid, text, text) from public, anon;
grant execute on function public.dispatch_task_chat(jsonb, text, bigint, text, text, boolean, boolean),
  public.claim_task_chat(uuid, uuid, text, bigint, text),
  public.report_task_chat(uuid, uuid, uuid, text, text) to authenticated;
