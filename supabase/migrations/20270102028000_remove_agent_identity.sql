-- The existing owner policy covers DELETE. The non-cascading foreign key
-- from agent_accounts protects assigned identities, even during reassignment.
grant delete on public.agent_identities to authenticated;
