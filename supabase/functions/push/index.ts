// Tells the user's phones of one of their chats, by Firebase push.
//
// Asked by the chat's worker (the chat waits on the user: its turn is
// over, or it asks something) or by the MCP tool `notify` (the agent's own
// word), always as the user: the chat and the phones' tokens are read
// under the user's own rights, so nobody is told of anyone else's chat.
//
// POST { chat: uuid, kind: "waiting" | "asking" | "said", text?: string }
// → { sent: number, muted?: true }
//
// The service account's key is the secret FCM_SERVICE_ACCOUNT, the JSON
// file Firebase hands out, whole.

import { createClient } from "npm:@supabase/supabase-js@2";
import { send, type ServiceAccount } from "./fcm.ts";
import { type PushChat, pushHandler } from "./handler.ts";

Deno.serve(pushHandler({
  delivery() {
    const secret = Deno.env.get("FCM_SERVICE_ACCOUNT");
    if (!secret) return null;
    const account = JSON.parse(secret) as ServiceAccount;
    return (token, data, collapse) => send(account, token, data, collapse);
  },
  openStore(authorization) {
    const db = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_ANON_KEY")!,
      {
        global: { headers: { Authorization: authorization! } },
        auth: { persistSession: false },
      },
    );
    return {
      async readChat(chat, includeExcerpt) {
        return await db
          .from("chats")
          .select(
            `id, title, prompt, muted${
              includeExcerpt ? ", first_message_excerpt" : ""
            }`,
          )
          .eq("id", chat)
          .maybeSingle<PushChat>();
      },
      async readTokens() {
        return await db.from("push_tokens").select("token");
      },
      async removeToken(token) {
        await db.from("push_tokens").delete().eq("token", token);
      },
    };
  },
}));
