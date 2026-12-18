// Store metadata and bytes through the Storage API. Its database DELETE
// rechecks task references under the same lock as sync, after listing.
const batchSize = 24;
const parallel = 4;
const requestTimeout = 8_000;

type Settings = { url: string; serviceKey: string; secret: string };
type Candidate = { name: string };

const json = (body: object, status = 200) => Response.json(body, { status });

const digest = (value: string) =>
  crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));

async function matches(provided: string, expected: string): Promise<boolean> {
  const [left, right] =
    (await Promise.all([digest(provided), digest(expected)]))
      .map((hash) => new Uint8Array(hash));
  let difference = 0;
  for (let i = 0; i < left.length; i++) difference |= left[i] ^ right[i];
  return difference === 0;
}

export function cleanup(settings: Settings, send: typeof fetch = fetch) {
  async function call(path: string, method: string, body: object) {
    return await send(new URL(path, settings.url), {
      method,
      headers: {
        apikey: settings.serviceKey,
        Authorization: `Bearer ${settings.serviceKey}`,
        "Content-Type": "application/json",
      },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(requestTimeout),
    });
  }

  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return json({ error: "POST only" }, 405);
    if (!settings.secret || !settings.serviceKey || !settings.url) {
      return json({ error: "Attachment cleanup is unavailable" }, 503);
    }
    const token = request.headers.get("Authorization");
    if (
      !token?.startsWith("Bearer ") ||
      !(await matches(token.slice(7), settings.secret))
    ) {
      return json({ error: "Unauthorized" }, 401);
    }

    let candidates: Candidate[];
    try {
      const response = await call(
        "/rest/v1/rpc/attachment_cleanup_candidates",
        "POST",
        { p_limit: batchSize },
      );
      if (!response.ok) {
        return json({ error: "Could not read candidates" }, 502);
      }
      candidates = await response.json();
    } catch {
      return json({ error: "Could not read candidates" }, 502);
    }

    let removed = 0;
    let deferred = 0;
    for (let offset = 0; offset < candidates.length; offset += parallel) {
      await Promise.all(
        candidates.slice(offset, offset + parallel).map(
          async ({ name }) => {
            try {
              // One path per request. A concurrent re-attach can refuse one
              // deletion without holding back unrelated paths.
              const response = await call(
                "/storage/v1/object/attachments",
                "DELETE",
                { prefixes: [name] },
              );
              if (!response.ok) {
                await response.body?.cancel();
                deferred++;
                return;
              }
              const result: unknown = await response.json();
              if (Array.isArray(result)) {
                removed += result.length;
              } else {
                deferred++;
              }
            } catch {
              deferred++;
            }
          },
        ),
      );
    }
    return json(
      { offered: candidates.length, removed, deferred },
      deferred === 0 ? 200 : 502,
    );
  };
}
