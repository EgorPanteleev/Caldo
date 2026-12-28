-- Only the digest of a random code and an encrypted, separate session
-- travel through Postgres. One outstanding invitation per account.
create table public.worker_pairings (
  owner_id uuid primary key references auth.users(id) on delete cascade,
  locator text unique not null check (locator ~ '^[0-9a-f]{64}$'),
  envelope text not null check (length(envelope) between 40 and 2048),
  expires_at timestamptz not null
);
alter table public.worker_pairings enable row level security;
revoke all on public.worker_pairings from public, anon, authenticated;

create function public.offer_worker_pairing(locator text, envelope text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  delete from public.worker_pairings where expires_at <= now();
  insert into public.worker_pairings values
    (auth.uid(), locator, envelope, now() + interval '3 minutes')
  on conflict (owner_id) do update set locator = excluded.locator,
    envelope = excluded.envelope, expires_at = excluded.expires_at;
end $$;

create function public.cancel_worker_pairing(locator text)
returns void language sql security definer set search_path = '' as $$
  delete from public.worker_pairings p where p.owner_id = auth.uid() and p.locator = $1;
$$;

-- Before login. Concurrent claims cannot both return the same envelope.
create function public.take_worker_pairing(locator text)
returns text language sql security definer set search_path = '' as $$
  delete from public.worker_pairings p where p.locator = $1 and p.expires_at > now()
  returning p.envelope;
$$;

revoke all on function public.offer_worker_pairing(text,text),
  public.cancel_worker_pairing(text), public.take_worker_pairing(text) from public, anon, authenticated;
grant execute on function public.offer_worker_pairing(text,text),
  public.cancel_worker_pairing(text) to authenticated;
grant execute on function public.take_worker_pairing(text) to anon;
