-- Photos and files said with a chat's first message, named as a message's
-- `files` are ([{key, name, mime, size}], in `chat-files`). The app puts
-- them there as it makes the chat, under the chat's id, and its worker
-- takes them down when it starts the chat with its first message — which,
-- for a chat made as a task, may be days later, so they wait on the row.
alter table public.chats add column files jsonb;
