-- Track attachment UUIDs from accepted task rows, whichever sync RPC wrote
-- them. Keep deletion in the Storage API so it owns the object bytes.
create schema caldo_attachment;

create table caldo_attachment.task_sources (
  user_id uuid not null references auth.users (id) on delete cascade,
  task_uuid uuid not null,
  keys text[] not null,
  readable boolean not null,
  primary key (user_id, task_uuid)
);
create index task_source_keys on caldo_attachment.task_sources using gin (keys);
create index unreadable_task_sources on caldo_attachment.task_sources (user_id)
  where not readable;

create table caldo_attachment.detached (
  user_id uuid not null references auth.users (id) on delete cascade,
  key text not null,
  since timestamptz not null,
  primary key (user_id, key)
);
create index detached_since on caldo_attachment.detached (since, user_id, key);

create table caldo_attachment.account_deletions (
  user_id uuid not null references auth.users (id) on delete cascade,
  session_id text not null,
  token_hash bytea not null,
  until_at timestamptz not null,
  primary key (user_id, session_id)
);

create function caldo_attachment.object_owner(name text)
returns uuid language sql immutable strict set search_path = ''
as $$
  select case when split_part(name, '/', 1) ~
    '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'
    and strpos(name, '/') > 0 then split_part(name, '/', 1)::uuid end;
$$;

create function caldo_attachment.object_key(name text)
returns text language sql immutable strict set search_path = ''
as $$
  select (regexp_match(name,
    '^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})$'
  ))[1];
$$;

-- Older clients send SQLite's JSON string. Accept an array too, and keep the
-- previous references if a newer or damaged representation is unreadable.
create function caldo_attachment.task_keys(value jsonb)
returns text[] language plpgsql immutable set search_path = ''
as $$
begin
  if value is null or value = 'null'::jsonb then return '{}'; end if;
  if jsonb_typeof(value) = 'string' then
    value := (value #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(value) is distinct from 'array' then return null; end if;
  if exists (
    select 1 from jsonb_array_elements(value) as item
    where jsonb_typeof(item -> 'file') is distinct from 'string'
  ) then return null; end if;
  return array(
    select distinct match.parts[1]
    from jsonb_array_elements(value) as item
    cross join lateral regexp_match(item ->> 'file',
      '^([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})/([^/\\]+)$'
    ) as match(parts)
    where match.parts[2] not in ('.', '..')
    order by match.parts[1]
  );
exception when invalid_text_representation then
  return null;
end;
$$;

create function caldo_attachment.referenced(owner uuid, object_key text)
returns boolean language sql stable set search_path = ''
as $$
  select exists (
    select 1 from caldo_attachment.task_sources
    where user_id = owner and keys @> array[object_key]
  );
$$;

create function caldo_attachment.eligible(owner uuid, object_key text, checked_at timestamptz)
returns boolean language sql stable set search_path = ''
as $$
  select exists (
    select 1 from caldo_attachment.detached
    where user_id = owner and key = object_key
      and since <= checked_at - interval '1 day'
  ) and not caldo_attachment.referenced(owner, object_key)
  and not exists (
    select 1 from caldo_attachment.task_sources
    where user_id = owner and not readable
  );
$$;

create function caldo_attachment.track_task()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  account_id uuid;
  task uuid;
  previous text[];
  current_keys text[];
begin
  if tg_op = 'DELETE' then
    if old.tbl <> 'tasks' then return null; end if;
    account_id := old.user_id;
    task := old.uuid;
    current_keys := '{}';
    -- Account deletion cascades through both the task rows and this projection.
    if not exists (select 1 from auth.users where id = account_id) then return null; end if;
  else
    if new.tbl <> 'tasks' then return null; end if;
    if tg_op = 'UPDATE' and new.deleted = old.deleted
       and (new.data -> 'attachments') is not distinct from (old.data -> 'attachments') then
      return null;
    end if;
    account_id := new.user_id;
    task := new.uuid;
    current_keys := case when new.deleted then '{}'::text[]
      else caldo_attachment.task_keys(new.data -> 'attachments') end;
  end if;

  -- Same ordering lock as the revision and legacy sync writers. Storage's
  -- actual DELETE takes it before checking what survived a competing edit.
  perform pg_advisory_xact_lock(hashtextextended(account_id::text, 0));
  select keys into previous from caldo_attachment.task_sources
    where user_id = account_id and task_uuid = task;

  if current_keys is null or cardinality(current_keys) > 0 then
    insert into caldo_attachment.task_sources (user_id, task_uuid, keys, readable)
      values (account_id, task, coalesce(current_keys, previous, '{}'), current_keys is not null)
    on conflict (user_id, task_uuid) do update
      set keys = excluded.keys, readable = excluded.readable;
    if current_keys is null then return null; end if;
  else
    delete from caldo_attachment.task_sources where user_id = account_id and task_uuid = task;
  end if;

  delete from caldo_attachment.detached
    where user_id = account_id and key = any(current_keys);
  insert into caldo_attachment.detached (user_id, key, since)
    select account_id, lost.key, clock_timestamp()
    from unnest(previous) as lost(key)
    where not (lost.key = any(current_keys))
      and not caldo_attachment.referenced(account_id, lost.key)
      and exists (
        select 1 from storage.objects where bucket_id = 'attachments'
          and name = account_id::text || '/' || lost.key
      )
    on conflict (user_id, key) do update set since = excluded.since;
  return null;
end;
$$;

create trigger track_task_attachments
  after insert or update of data, deleted or delete on public.sync_rows
  for each row execute function caldo_attachment.track_task();

-- Rebuild the projection before starting the grace period for old orphans.
-- Installing the triggers holds write locks until this migration commits.
insert into caldo_attachment.task_sources (user_id, task_uuid, keys, readable)
select r.user_id, r.uuid, coalesce(parsed.keys, '{}'), parsed.keys is not null
from public.sync_rows r
cross join lateral (select caldo_attachment.task_keys(r.data -> 'attachments') as keys) parsed
where r.tbl = 'tasks' and not r.deleted
  and (parsed.keys is null or cardinality(parsed.keys) > 0);

create function caldo_attachment.deleting_account(owner uuid)
returns boolean language sql stable set search_path = ''
as $$
  select exists (
    select 1 from caldo_attachment.account_deletions
      where user_id = owner and until_at > statement_timestamp()
  );
$$;

create function caldo_attachment.deletion_proof_valid(
  account_id uuid, token text, session_key text, checked_at timestamptz
) returns boolean language sql stable set search_path = ''
as $$
  select coalesce(token ~ '^[0-9a-f]{64}$' and session_key <> '', false) and exists (
    select 1 from caldo_attachment.account_deletions
    where user_id = account_id
      and session_id = session_key
      and token_hash = sha256(convert_to(token, 'UTF8'))
      and until_at > checked_at
  );
$$;

create function caldo_attachment.caller_delete_allowed()
returns boolean language sql stable security definer set search_path = ''
as $$
  select case when headers ? 'x-caldo-account-deletion' then
    current_setting('request.method', true) is not distinct from 'DELETE'
    and caldo_attachment.deletion_proof_valid(
      auth.uid(), headers ->> 'x-caldo-account-deletion',
      auth.jwt() ->> 'session_id', statement_timestamp()
    )
    else true end
  from (select nullif(current_setting('request.headers', true), '')::jsonb as headers) request;
$$;

-- Storage authenticates the bulk DELETE bearer and runs the caller RLS probe
-- before elevating the write. It passes the verified request's original headers
-- and the server-set operation into that write, replacing request.jwt.claims.
-- Recover the authenticated caller only in this Storage operation.
create function caldo_attachment.verified_storage_delete_claims(headers jsonb)
returns jsonb language plpgsql stable set search_path = ''
as $$
declare
  claims text;
begin
  if current_setting('storage.operation', true) is distinct from 'storage.object.delete_many'
     or current_setting('request.method', true) is distinct from 'DELETE' then
    return null;
  end if;
  claims := substring(headers ->> 'authorization'
    from '(?i)^Bearer[[:space:]]+[a-z0-9_-]+[.]([a-z0-9_-]+)[.][a-z0-9_-]+$');
  if claims is null then return null; end if;
  return convert_from(decode(
    translate(claims, '-_', '+/') || repeat('=', (4 - length(claims) % 4) % 4),
    'base64'
  ), 'UTF8')::jsonb;
exception
  when invalid_parameter_value or invalid_text_representation or character_not_in_repertoire then
    return null;
end;
$$;

create function caldo_attachment.owner_delete_request(account_id uuid, checked_at timestamptz)
returns boolean language sql stable set search_path = ''
as $$
  select coalesce(
    caller ->> 'role' = 'authenticated' and caller ->> 'sub' = account_id::text
    and case when headers ? 'x-caldo-account-deletion' then
      caldo_attachment.deletion_proof_valid(
        account_id, headers ->> 'x-caldo-account-deletion', caller ->> 'session_id', checked_at
      )
      else true -- Keep the shipped client's owner-only bulk delete during rollout.
    end,
    false
  )
  from (select nullif(current_setting('request.headers', true), '')::jsonb as headers) request
  cross join lateral (select caldo_attachment.verified_storage_delete_claims(headers) as caller) context;
$$;

create function public.set_attachment_account_deletion(p_active boolean)
returns text language plpgsql security definer set search_path = ''
as $$
declare
  account_id uuid := auth.uid();
  session_key text := nullif(auth.jwt() ->> 'session_id', '');
  token text;
begin
  if account_id is null or session_key is null then
    raise exception 'account deletion needs a signed-in session' using errcode = '28000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(account_id::text, 0));
  delete from caldo_attachment.account_deletions
    where user_id = account_id and (session_id = session_key or until_at <= statement_timestamp());
  if p_active then
    token := encode(extensions.gen_random_bytes(32), 'hex');
    insert into caldo_attachment.account_deletions (user_id, session_id, token_hash, until_at)
      values (
        account_id,
        session_key,
        sha256(convert_to(token, 'UTF8')),
        clock_timestamp() + interval '15 minutes'
      );
  end if;
  return token;
end;
$$;
revoke all on function public.set_attachment_account_deletion(boolean) from public, anon;
grant execute on function public.set_attachment_account_deletion(boolean) to authenticated;

create function caldo_attachment.track_object()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  account_id uuid;
  attachment_key text;
begin
  if tg_op = 'UPDATE' then
    if (new.bucket_id, new.name) is distinct from (old.bucket_id, old.name)
       and (old.bucket_id = 'attachments' or new.bucket_id = 'attachments') then
      raise exception 'task attachment paths cannot be moved' using errcode = '42501';
    end if;
    if new.version is not distinct from old.version then return null; end if;
  end if;
  if new.bucket_id <> 'attachments' then return null; end if;
  account_id := caldo_attachment.object_owner(new.name);
  if account_id is null then return null; end if;
  perform pg_advisory_xact_lock(hashtextextended(account_id::text, 0));
  if caldo_attachment.deleting_account(account_id) then
    raise exception 'attachment uploads are paused during account deletion' using errcode = '55000';
  end if;

  attachment_key := caldo_attachment.object_key(new.name);
  if attachment_key is not null and not caldo_attachment.referenced(account_id, attachment_key) then
    -- A newly uploaded copy gets its own grace period, even at a reused path.
    insert into caldo_attachment.detached values (account_id, attachment_key, clock_timestamp())
      on conflict (user_id, key) do update set since = excluded.since;
  end if;
  return null;
end;
$$;

create function caldo_attachment.guard_storage_delete()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  account_id uuid;
  attachment_key text;
begin
  if old.bucket_id <> 'attachments' then return old; end if;
  account_id := caldo_attachment.object_owner(old.name);
  if account_id is null then return old; end if;
  attachment_key := caldo_attachment.object_key(old.name);
  perform pg_advisory_xact_lock(hashtextextended(account_id::text, 0));

  -- The upload pause grants no permission. Service-role cleanup always
  -- checks current references and grace, even during account deletion.
  if not caldo_attachment.owner_delete_request(account_id, clock_timestamp()) and
     (attachment_key is null or not caldo_attachment.eligible(account_id, attachment_key, clock_timestamp())) then
    raise exception 'attachment is still protected by retention' using errcode = '42501';
  end if;
  delete from caldo_attachment.detached d where d.user_id = account_id and d.key = attachment_key;
  return old;
end;
$$;

create trigger track_attachment_objects
  after insert or update of bucket_id, name, version on storage.objects
  for each row execute function caldo_attachment.track_object();
create trigger guard_attachment_object_delete
  before delete on storage.objects
  for each row execute function caldo_attachment.guard_storage_delete();

insert into caldo_attachment.detached (user_id, key, since)
select distinct u.id, parsed.key, statement_timestamp()
from storage.objects o
cross join lateral (
  select caldo_attachment.object_owner(o.name) as owner,
         caldo_attachment.object_key(o.name) as key
) parsed
join auth.users u on u.id = parsed.owner
where o.bucket_id = 'attachments' and parsed.key is not null
  and not caldo_attachment.referenced(u.id, parsed.key);

-- Owner RLS still allows shipped clients to delete files. A client using the
-- handshake must also prove this request belongs to the confirmed session.
create policy "delete attachments with account" on storage.objects
  as restrictive for delete to authenticated using (
    bucket_id <> 'attachments' or (select caldo_attachment.caller_delete_allowed())
  );

-- Trigger functions are internal. RLS needs only the session predicate.
revoke all on all functions in schema caldo_attachment from public;
grant usage on schema caldo_attachment to authenticated;
grant execute on function caldo_attachment.caller_delete_allowed() to authenticated;

create function public.attachment_cleanup_candidates(p_limit integer default 50)
returns table (name text) language sql stable security definer set search_path = ''
as $$
  select o.name
  from caldo_attachment.detached d
  join storage.objects o on o.bucket_id = 'attachments'
    and o.name = d.user_id::text || '/' || d.key
  where d.since <= statement_timestamp() - interval '1 day'
    and caldo_attachment.eligible(d.user_id, d.key, statement_timestamp())
    and not caldo_attachment.deleting_account(d.user_id)
  order by d.since, d.user_id, d.key
  limit least(greatest(coalesce(p_limit, 50), 1), 100);
$$;
revoke all on function public.attachment_cleanup_candidates(integer)
  from public, anon, authenticated;
grant execute on function public.attachment_cleanup_candidates(integer) to service_role;

-- Compatible rollout leaves delete_account available to shipped clients.
-- The new flow only finalizes while its proof is active and Storage is empty.
create function public.finish_attachment_account_deletion(p_token text)
returns void language plpgsql security definer set search_path = ''
as $$
declare
  account_id uuid := auth.uid();
begin
  if account_id is null then
    raise exception 'not signed in' using errcode = '28000';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(account_id::text, 0));
  if not caldo_attachment.deletion_proof_valid(
    account_id, p_token, auth.jwt() ->> 'session_id', clock_timestamp()
  ) then
    raise exception 'account deletion confirmation expired or invalid' using errcode = '42501';
  end if;
  if exists (
    select 1 from storage.objects where bucket_id = 'attachments'
      and caldo_attachment.object_owner(name) = account_id
  ) then
    raise exception 'attachments remain; retry account deletion'
      using errcode = '55000';
  end if;
  delete from auth.users where id = account_id;
end
$$;
revoke all on function public.finish_attachment_account_deletion(text) from public, anon;
grant execute on function public.finish_attachment_account_deletion(text) to authenticated;
