-- A message of the user's edited in the app: its worker writes the new
-- words into the message's item, marked edited, and tells the agent what
-- it said before and what it says now.
alter table public.chat_in drop constraint chat_in_kind_check;
alter table public.chat_in add constraint chat_in_kind_check
  check (kind in ('keys', 'line', 'size', 'stop', 'start', 'answer',
                  'interrupt', 'mode', 'settings', 'clear', 'picture',
                  'compact', 'edit'));
