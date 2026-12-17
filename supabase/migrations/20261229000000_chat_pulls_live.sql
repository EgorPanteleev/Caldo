-- Refresh the chat list when a worker records a pull request.
alter publication supabase_realtime add table public.chat_pulls;
