-- Messages left before a chat begins can carry uploads like live messages.
alter table public.chat_later add column files jsonb;
