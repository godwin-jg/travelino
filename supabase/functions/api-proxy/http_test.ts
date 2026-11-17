import { assert, assertEquals, assertFalse, assertRejects } from "@std/assert";
import { fetchWithTimeout, isAbort, UpstreamTimeout } from "./http.ts";
import type { Deps, FetchFn } from "./types.ts";

const depsWith = (fetch: FetchFn) => ({ fetch }) as unknown as Deps;

Deno.test("fetchWithTimeout: past the deadline it rejects with UpstreamTimeout", async () => {
  // A fetch that never answers and ignores the signal.
  let signal: AbortSignal | undefined;
  const hanging = depsWith((_, init) => {
    signal = init?.signal ?? undefined;
    return new Promise<Response>(() => {});
  });
  await assertRejects(() => fetchWithTimeout(hanging, "https://x.test/", {}, 20), UpstreamTimeout);
  assert(signal?.aborted);

  // A fetch that rejects with the runtime's own AbortError is normalized.
  const aborting = depsWith((_, init) =>
    new Promise<Response>((_, reject) => {
      init?.signal?.addEventListener("abort", () => reject(new DOMException("x", "AbortError")));
    })
  );
  await assertRejects(() => fetchWithTimeout(aborting, "https://x.test/", {}, 20), UpstreamTimeout);
});

Deno.test("fetchWithTimeout: other failures and answers pass through, timer cleared", async () => {
  const failing = depsWith(() => Promise.reject(new TypeError("dns error")));
  await assertRejects(() => fetchWithTimeout(failing, "https://x.test/", {}, 1_000), TypeError);
  const ok = depsWith(() => Promise.resolve(new Response("hi")));
  const res = await fetchWithTimeout(ok, "https://x.test/", {}, 1_000);
  assertEquals(await res.text(), "hi");
  // The test sanitizer fails this test if either 1 s timer is left running.
});

Deno.test("fetchWithTimeout: a real fetch to a silent local server times out", async () => {
  let release!: () => void;
  const released = new Promise<void>((resolve) => release = resolve);
  const server = Deno.serve({ hostname: "127.0.0.1", port: 0, onListen() {} }, async () => {
    await released;
    return new Response("late");
  });
  try {
    const deps = depsWith((input, init) => fetch(input, init));
    const err = await assertRejects(
      () => fetchWithTimeout(deps, `http://127.0.0.1:${server.addr.port}/`, {}, 50),
      UpstreamTimeout,
    );
    assert(isAbort(err));
  } finally {
    release();
    await server.shutdown();
  }
});

Deno.test("fetchWithTimeout: a body still streaming after the deadline is not cut", async () => {
  const encoder = new TextEncoder();
  const server = Deno.serve({ hostname: "127.0.0.1", port: 0, onListen() {} }, () => {
    const body = new ReadableStream<Uint8Array>({
      async start(c) {
        c.enqueue(encoder.encode("a"));
        await new Promise((r) => setTimeout(r, 120));
        c.enqueue(encoder.encode("b"));
        c.close();
      },
    });
    return new Response(body);
  });
  try {
    const deps = depsWith((input, init) => fetch(input, init));
    const res = await fetchWithTimeout(deps, `http://127.0.0.1:${server.addr.port}/`, {}, 40);
    assertEquals(await res.text(), "ab");
  } finally {
    await server.shutdown();
  }
});

Deno.test("isAbort: timeouts and aborts only", () => {
  assert(isAbort(new UpstreamTimeout()));
  assert(isAbort(new DOMException("x", "AbortError")));
  assert(isAbort(new DOMException("x", "TimeoutError")));
  assertFalse(isAbort(new TypeError("connection reset")));
  assertFalse(isAbort(new Error("x")));
  assertFalse(isAbort(null));
  assertFalse(isAbort("AbortError"));
});
