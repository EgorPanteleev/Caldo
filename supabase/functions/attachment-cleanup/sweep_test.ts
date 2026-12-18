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
  const unexpected: typeof fetch = () => {
    throw new Error("Unauthorized requests must never reach Supabase");
  };
  expect((await cleanup(env, unexpected)(request("different"))).status, 401);
  expect(
    (await cleanup({ ...env, secret: "" }, unexpected)(request())).status,
    503,
  );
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
