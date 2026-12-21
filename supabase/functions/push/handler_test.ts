import { type PushChat, pushHandler, type PushStore } from "./handler.ts";

const chat = {
  id: "stored-chat",
  title: null,
  prompt: null,
  muted: false,
  first_message_excerpt: "One two three four five six seven",
} satisfies PushChat;

const authorization = "Bearer fake-caller";
const url = "https://example.test/push";

function request(kind = "waiting", text?: unknown) {
  return new Request(url, {
    method: "POST",
    headers: { Authorization: authorization },
    body: JSON.stringify({ chat: "requested-chat", kind, text }),
  });
}

function expect(actual: unknown, expected: unknown) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(
      `Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`,
    );
  }
}

async function expectResponse(
  response: Response,
  status: number,
  body: unknown,
) {
  expect(response.status, status);
  expect(response.headers.get("content-type"), "application/json");
  expect(await response.json(), body);
}

function fixture(store: Partial<PushStore> = {}) {
  const reads: [string, boolean][] = [];
  const deliveries: {
    token: string;
    data: Record<string, string>;
    collapse: string;
  }[] = [];
  const removed: string[] = [];
  const handler = pushHandler({
    openStore(header) {
      expect(header, authorization);
      return {
        readChat(id, excerpt) {
          reads.push([id, excerpt]);
          return Promise.resolve({ data: chat, error: null });
        },
        readTokens: () =>
          Promise.resolve({ data: [{ token: "sent" }], error: null }),
        removeToken(token) {
          removed.push(token);
          return Promise.resolve();
        },
        ...store,
      };
    },
    delivery: () => (token, data, collapse) => {
      deliveries.push({ token, data, collapse });
      if (token === "sent" || token === "gone" || token === "failed") {
        return Promise.resolve(token);
      }
      throw new Error(`Unexpected token ${token}`);
    },
  });
  return { handler, reads, deliveries, removed };
}

Deno.test("push checks the method and configuration before opening the store", async () => {
  let configurationReads = 0;
  const handler = pushHandler({
    delivery() {
      configurationReads++;
      return null;
    },
    openStore: () => {
      throw new Error("Unexpected store");
    },
  });
  await expectResponse(await handler(new Request(url)), 405, {
    error: "POST only",
  });
  expect(configurationReads, 0);
  await expectResponse(await handler(request()), 503, {
    error: "FCM_SERVICE_ACCOUNT is not set",
  });
  expect(configurationReads, 1);
});

Deno.test("push rejects malformed bodies and unsupported kinds before lookup", async () => {
  const { handler, reads, deliveries } = fixture();
  await expectResponse(
    await handler(
      new Request(url, {
        method: "POST",
        body: "not JSON",
      }),
    ),
    400,
    { error: "Not JSON" },
  );
  await expectResponse(await handler(request("unknown")), 400, {
    error: "Give chat and kind (waiting, asking, said)",
  });
  expect(reads, []);
  expect(deliveries, []);
});

Deno.test("push uses the caller and the current chat excerpt", async () => {
  const { handler, reads, deliveries } = fixture();
  await expectResponse(await handler(request("waiting", "  Hello  ")), 200, {
    sent: 1,
  });
  expect(reads, [["requested-chat", true]]);
  expect(deliveries, [{
    token: "sent",
    data: {
      chat: chat.id,
      kind: "waiting",
      title: "One two three four five six",
      text: "Hello",
    },
    collapse: chat.id,
  }]);
});

Deno.test("push retries without the excerpt on the older schema", async () => {
  const tries: boolean[] = [];
  const { handler, deliveries } = fixture({
    readChat(_id, includeExcerpt) {
      tries.push(includeExcerpt);
      return Promise.resolve(
        includeExcerpt
          ? {
            data: null,
            error: { code: "42703", message: "missing first_message_excerpt" },
          }
          : { data: { ...chat, prompt: "Legacy opening prompt" }, error: null },
      );
    },
  });
  await expectResponse(await handler(request()), 200, { sent: 1 });
  expect(tries, [true, false]);
  expect(deliveries[0].data.title, "Legacy opening prompt");
});

Deno.test("push returns chat and token lookup failures without sending", async () => {
  for (
    const [result, status, message] of [
      [{ data: null, error: null }, 404, "No such chat"],
      [
        { data: null, error: { code: "42703", message: "missing muted" } },
        500,
        "missing muted",
      ],
    ] as const
  ) {
    const { handler, deliveries } = fixture({
      readChat(_id, includeExcerpt) {
        expect(includeExcerpt, true);
        return Promise.resolve(result);
      },
    });
    await expectResponse(await handler(request()), status, { error: message });
    expect(deliveries, []);
  }

  const { handler, deliveries } = fixture({
    readTokens: () =>
      Promise.resolve({
        data: null,
        error: { code: "08006", message: "token lookup failed" },
      }),
  });
  await expectResponse(await handler(request()), 500, {
    error: "token lookup failed",
  });
  expect(deliveries, []);
});

Deno.test("muted chats skip waiting and asking, but still deliver said", async () => {
  let tokenReads = 0;
  const { handler, deliveries } = fixture({
    readChat: () =>
      Promise.resolve({ data: { ...chat, muted: true }, error: null }),
    readTokens() {
      tokenReads++;
      return Promise.resolve({ data: [{ token: "sent" }], error: null });
    },
  });
  for (const kind of ["waiting", "asking"]) {
    await expectResponse(await handler(request(kind)), 200, {
      sent: 0,
      muted: true,
    });
  }
  expect(deliveries, []);
  expect(tokenReads, 0);
  await expectResponse(await handler(request("said", 123)), 200, { sent: 1 });
  expect(deliveries[0].data.kind, "said");
  expect(deliveries[0].data.text, "");
  expect(tokenReads, 1);
});

Deno.test("push counts successes and retires only gone tokens", async () => {
  const { handler, deliveries, removed } = fixture({
    readTokens: () =>
      Promise.resolve({
        data: [{ token: "gone" }, { token: "sent" }, { token: "failed" }],
        error: null,
      }),
  });
  await expectResponse(await handler(request("said", "x".repeat(1500))), 200, {
    sent: 1,
  });
  expect(deliveries.map(({ token }) => token), ["gone", "sent", "failed"]);
  expect(deliveries[0].data.text, `${"x".repeat(999)}…`);
  expect(removed, ["gone"]);
});
