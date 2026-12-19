alter table public.chat_items
  add column reaction text check (
    reaction is null or (
      kind in ('user', 'text') and reaction in ('👍', '👎', '❤️', '😂', '🎉')
    )
  ),
  add column reaction_version integer not null default 0;

-- Transcript writes and edits keep their existing contract. Order changes
-- to the reaction independently, including a removal and a later re-add.
create function public.chat_item_reaction_version()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.reaction is distinct from old.reaction then
    new.reaction_version := old.reaction_version + 1;
  else
    new.reaction_version := old.reaction_version;
  end if;
  return new;
end;
$$;

create trigger chat_item_reaction_version
before update on public.chat_items
for each row execute function public.chat_item_reaction_version();
