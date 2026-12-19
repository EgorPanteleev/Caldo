import { cleanup } from "./sweep.ts";

const env = {
  url: "http://127.0.0.1:1234",
  serviceKey: "test-service-key",
  secret: "test-scheduler-key",
};

function request(token = env.secret) {
  return new Request("http://127.0.0.1/attachment-cleanup", {
    method: "POST",
    headers: { Authorization: `Bearer ${token}` },
    body: '{"paths":["requester-supplied-path"]}',
  });
}

function expect(actual: unknown, expected: unknown) {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(
      `Expected ${JSON.stringify(expected)}, got ${JSON.stringify(actual)}`,
    );
  }
}

Deno.test("cleanup requires its scheduler secret and fails closed if unconfigured", async () => {
  let calls = 0;
  const unexpected: typeof fetch = () => {
    calls++;
    throw new Error("Unauthorized requests must never reach Supabase");
  };
  expect((await cleanup(env, unexpected)(request("different"))).status, 401);
  expect(
    (await cleanup({ ...env, secret: "" }, unexpected)(request())).status,
    503,
  );
  expect(calls, 0);
});

Deno.test("cleanup stops when the candidate listing fails", async () => {
  const failures = [
    () => Response.json({ error: "Unavailable" }, { status: 503 }),
    () => new Response("Invalid JSON"),
    () => {
      throw new TypeError("Connection closed");
    },
  ];
  for (const fail of failures) {
    const calls: string[] = [];
    const send: typeof fetch = (input) => {
      calls.push(new URL(input as URL).pathname);
      return Promise.resolve(fail());
    };
    const response = await cleanup(env, send)(request());
    expect(response.status, 502);
    expect(await response.json(), { error: "Could not read candidates" });
    expect(calls, ["/rest/v1/rpc/attachment_cleanup_candidates"]);
  }
});

Deno.test("cleanup removes server candidates only and retries a refused path on a later pass", async () => {
  let available = ["owner/first", "owner/second"];
  let refused = true;
  const attempts: string[] = [];
  const send: typeof fetch = (input, init) => {
    const url = new URL(input as URL);
    const headers = new Headers(init?.headers);
    expect(headers.get("Authorization"), `Bearer ${env.serviceKey}`);
    const args = JSON.parse(init?.body as string);
    if (url.pathname === "/rest/v1/rpc/attachment_cleanup_candidates") {
      expect(init?.method, "POST");
      expect(args, { p_limit: 24 });
      return Promise.resolve(
        Response.json(available.map((name) => ({ name }))),
      );
    }
    expect(url.pathname, "/storage/v1/object/attachments");
    expect(init?.method, "DELETE");
    expect(args.prefixes.length, 1);
    const [path] = args.prefixes;
    attempts.push(path);
    if (path === "owner/first" && refused) {
      refused = false;
      return Promise.resolve(Response.json({}, { status: 425 }));
    }
    available = available.filter((name) => name !== path);
    return Promise.resolve(Response.json([{ name: path }]));
  };
  const handler = cleanup(env, send);
  const first = await handler(request());
  expect(first.status, 502);
  expect(await first.json(), { offered: 2, removed: 1, deferred: 1 });
  expect(await (await handler(request())).json(), {
    offered: 1,
    removed: 1,
    deferred: 0,
  });
  expect(await (await handler(request())).json(), {
    offered: 0,
    removed: 0,
    deferred: 0,
  });
  expect(attempts, ["owner/first", "owner/second", "owner/first"]);
});

Deno.test("cleanup limits concurrent deletions and lets later paths finish after an error", async () => {
  const candidates = Array.from({ length: 10 }, (_, n) => ({
    name: `owner/file-${n}`,
  }));
  const attempts: string[] = [];
  let active = 0;
  let peak = 0;
  const send: typeof fetch = async (input, init) => {
    const { pathname } = new URL(input as URL);
    if (pathname === "/rest/v1/rpc/attachment_cleanup_candidates") {
      return Response.json(candidates);
    }

    expect(pathname, "/storage/v1/object/attachments");
    const { prefixes } = JSON.parse(init?.body as string);
    expect(prefixes.length, 1);
    const [name] = prefixes;
    attempts.push(name);
    peak = Math.max(peak, ++active);
    try {
      // Let the other deletions in the same batch enter fetch.
      await Promise.resolve();
      if (name === candidates[0].name) throw new TypeError("Connection closed");
      if (name === candidates[1].name) {
        return Response.json({ unexpected: true });
      }
      return Response.json([{ name }]);
    } finally {
      active--;
    }
  };
  const response = await cleanup(env, send)(request());
  expect(response.status, 502);
  expect(await response.json(), { offered: 10, removed: 8, deferred: 2 });
  expect(attempts, candidates.map(({ name }) => name));
  expect(peak, 4);
});
