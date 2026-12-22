import { chatTitle } from "./chat_title.ts";

export interface PushChat {
  id: string;
  title: string | null;
  prompt: string | null;
  muted: boolean;
  first_message_excerpt?: string | null;
}

type Read<T> = {
  data: T | null;
  error: { code: string; message: string } | null;
};

export interface PushStore {
  readChat(chat: string, includeExcerpt: boolean): Promise<Read<PushChat>>;
  readTokens(): Promise<Read<{ token: string }[]>>;
  removeToken(token: string): Promise<void>;
}

type Deliver = (
  token: string,
  data: Record<string, string>,
  collapse: string,
) => Promise<"sent" | "gone" | "failed">;

export interface PushDependencies {
  delivery(): Deliver | null;
  openStore(authorization: string | null): PushStore;
}

const kinds = ["waiting", "asking", "said"];

const answer = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });

const clip = (text: string, most: number) =>
  text.length <= most ? text : `${text.slice(0, most - 1).trimEnd()}…`;

export function pushHandler({ delivery, openStore }: PushDependencies) {
  return async (req: Request): Promise<Response> => {
    if (req.method !== "POST") return answer({ error: "POST only" }, 405);
    const deliver = delivery();
    if (!deliver) {
      return answer({ error: "FCM_SERVICE_ACCOUNT is not set" }, 503);
    }

    let ask: { chat?: unknown; kind?: unknown; text?: unknown };
    try {
      ask = await req.json();
    } catch {
      return answer({ error: "Not JSON" }, 400);
    }
    const kind = `${ask.kind ?? ""}`;
    if (typeof ask.chat !== "string" || !kinds.includes(kind)) {
      return answer({ error: `Give chat and kind (${kinds.join(", ")})` }, 400);
    }

    const store = openStore(req.headers.get("Authorization"));
    const current = await store.readChat(ask.chat, true);
    const { data: chat, error } = current.error?.code === "42703" &&
        current.error.message.includes("first_message_excerpt")
      ? await store.readChat(ask.chat, false)
      : current;
    if (error) return answer({ error: error.message }, 500);
    if (!chat) return answer({ error: "No such chat" }, 404);
    // Muting suppresses activity notices. An explicit notify still goes out.
    if (chat.muted && kind !== "said") return answer({ sent: 0, muted: true });

    const { data: phones, error: unread } = await store.readTokens();
    if (unread) return answer({ error: unread.message }, 500);

    const data = {
      chat: chat.id,
      kind,
      title: clip(chatTitle(chat), 80),
      text: clip(typeof ask.text === "string" ? ask.text.trim() : "", 1000),
    };
    const outcomes = await Promise.all(
      (phones ?? []).map(async ({ token }) => {
        const outcome = await deliver(token, data, chat.id);
        if (outcome === "gone") await store.removeToken(token);
        return outcome;
      }),
    );
    return answer({
      sent: outcomes.filter((outcome) => outcome === "sent").length,
    });
  };
}
