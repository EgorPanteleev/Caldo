-- A chat that carries on by itself whenever the account's limit stops it
-- (asked 2026-11-30: "add ability to set autocontinue to chat after limit
-- reset"), not only the once its limit card's switch was turned on: its
-- worker leaves the carrying on for later as the limit is reached.

alter table public.chats
  add column carry_on boolean not null default false;
