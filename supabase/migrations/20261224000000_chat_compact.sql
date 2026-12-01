-- A chat's context compacted, as Claude's /compact does: its worker has
-- the program sum up what was said once the turn under way ends, and the
-- session goes on from the summary. Asked from the app (`/compact`).
alter table public.chat_in drop constraint chat_in_kind_check;
alter table public.chat_in add constraint chat_in_kind_check
  check (kind in ('keys', 'line', 'size', 'stop', 'start', 'answer',
                  'interrupt', 'mode', 'settings', 'clear', 'picture',
                  'compact'));
