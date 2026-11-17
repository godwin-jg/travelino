import { assertEquals } from "@std/assert";
import { UpstreamTimeout } from "./http.ts";
import { normalizeQuery } from "./routes/unsplash.ts";
import { errorBody, harness, jsonOk, UNSPLASH_KEY } from "./testing.ts";
import type { FetchCall } from "./testing.ts";

const RANDOM_PHOTO = {
  id: "abc",
  urls: { raw: "https://images.unsplash.com/raw", regular: "https://images.unsplash.com/regular" },
  user: { name: "Ada Lovelace", links: { html: "https://unsplash.com/@ada", photos: "x" } },
  links: {
    html: "https://unsplash.com/photos/abc",
    download_location: "https://api.unsplash.com/photos/abc/download?ixid=xyz",
  },
  exif: { make: "Canon" },
};

const SUBSET = {
  urls: { regular: "https://images.unsplash.com/regular" },
  user: { name: "Ada Lovelace", links: { html: "https://unsplash.com/@ada" } },
  links: { html: "https://unsplash.com/photos/abc" },
};

function unsplashUpstream(photo: unknown = RANDOM_PHOTO) {
  return (call: FetchCall) => {
    if (call.url.pathname.endsWith("/download")) return jsonOk({ url: "https://dl" });
    return jsonOk(photo);
  };
}

Deno.test("unsplash: cache miss fetches, triggers download, caches, charges 1", async () => {
  const h = harness({ upstream: unsplashUpstream() });
  const res = await h.request(
    "/unsplash/random?query=%20Lisbon%20%20Old%20Town%20&client_id=CLIENT",
  );
  assertEquals(res.status, 200);
  assertEquals(await res.json(), SUBSET);

  assertEquals(h.calls.length, 2);
  const [random, download] = h.calls;
  assertEquals(random.url.origin + random.url.pathname, "https://api.unsplash.com/photos/random");
  assertEquals(random.url.searchParams.get("query"), "lisbon old town");
  assertEquals(random.url.searchParams.get("orientation"), "landscape");
  assertEquals(random.url.searchParams.has("client_id"), false);
  assertEquals(random.headers.get("authorization"), `Client-ID ${UNSPLASH_KEY}`);
  assertEquals(download.url.toString(), RANDOM_PHOTO.links.download_location);
  assertEquals(download.headers.get("authorization"), `Client-ID ${UNSPLASH_KEY}`);

  assertEquals(h.cacheWrites, ["lisbon old town"]);
  assertEquals(h.cache.get("lisbon old town")!.photo, SUBSET);
  assertEquals(h.quota.net("unsplash"), 1);
});

Deno.test("unsplash: cache hit returns the stored photo with no call and no charge", async () => {
  const h = harness({ upstream: unsplashUpstream() });
  const first = await h.request("/unsplash/random?query=Porto");
  await first.body?.cancel();
  const callsAfterMiss = h.calls.length;

  const res = await h.request("/unsplash/random?query=PORTO");
  assertEquals(res.status, 200);
  assertEquals(await res.json(), SUBSET);
  assertEquals(h.calls.length, callsAfterMiss);
  assertEquals(h.quota.calls.length, 1);
});

Deno.test("unsplash: a cache hit is served even when the key is not configured", async () => {
  const h = harness({ env: { UNSPLASH_ACCESS_KEY: undefined } });
  h.cache.set("rome", { photo: SUBSET, fetched_at: "2026-11-17T06:00:00Z" });
  const res = await h.request("/unsplash/random?query=rome");
  assertEquals(res.status, 200);
  await res.body?.cancel();
  const miss = await h.request("/unsplash/random?query=paris");
  assertEquals(miss.status, 503);
  assertEquals((await errorBody(miss)).reason, "not_configured");
  assertEquals(h.quota.calls.length, 0);
});

Deno.test("unsplash: an entry older than 24 h is a miss and gets refreshed", async () => {
  const h = harness({ upstream: unsplashUpstream() });
  h.cache.set("oslo", {
    photo: { ...SUBSET, urls: { regular: "https://images.unsplash.com/old" } },
    fetched_at: "2026-11-16T11:59:00Z", // 24 h 1 min before the harness clock
  });
  const res = await h.request("/unsplash/random?query=oslo");
  assertEquals((await res.json()).urls.regular, "https://images.unsplash.com/regular");
  assertEquals(h.cacheWrites, ["oslo"]);
  assertEquals(h.quota.net("unsplash"), 1);
});

Deno.test("unsplash: 401/403/429 -> 503 upstream_limited and nothing cached", async () => {
  for (const status of [401, 403, 429]) {
    const h = harness({ upstream: () => new Response("Rate Limit Exceeded", { status }) });
    const res = await h.request("/unsplash/random?query=bergen");
    assertEquals(res.status, 503, String(status));
    const err = await errorBody(res);
    assertEquals(err.reason, "upstream_limited");
    assertEquals(err.status, "UNAVAILABLE");
    assertEquals(h.cacheWrites, []);
    assertEquals(h.calls.length, 1);
  }
});

Deno.test("unsplash: 5xx refunds; 404 is not_found; neither is cached", async () => {
  const h = harness({ upstream: () => new Response("boom", { status: 502 }) });
  const res = await h.request("/unsplash/random?query=x");
  assertEquals(res.status, 502);
  assertEquals((await errorBody(res)).reason, "upstream_error");
  assertEquals(h.quota.net("unsplash"), 0);

  const h2 = harness({ upstream: () => jsonOk({ errors: ["No photos found."] }, 404) });
  const res2 = await h2.request("/unsplash/random?query=zzzz");
  assertEquals(res2.status, 404);
  await res2.body?.cancel();
  assertEquals(h.cacheWrites.length + h2.cacheWrites.length, 0);
});

Deno.test("unsplash: a timeout stays charged; a connection failure is refunded", async () => {
  let failure: unknown = new UpstreamTimeout();
  const h = harness({ upstream: () => Promise.reject(failure) });
  const res = await h.request("/unsplash/random?query=x");
  assertEquals(res.status, 502);
  assertEquals((await errorBody(res)).reason, "upstream_error");
  assertEquals(h.quota.net("unsplash"), 1);

  failure = new TypeError("connection refused");
  const res2 = await h.request("/unsplash/random?query=y");
  assertEquals(res2.status, 502);
  await res2.body?.cancel();
  assertEquals(h.quota.calls.map((c) => c.units), [1, 1, -1]);
  assertEquals(h.cacheWrites.length, 0);
});

Deno.test("unsplash: a download_location off api.unsplash.com is never called", async () => {
  const h = harness({
    upstream: unsplashUpstream({
      ...RANDOM_PHOTO,
      links: { html: "h", download_location: "https://evil.example/collect" },
    }),
  });
  const res = await h.request("/unsplash/random?query=lima");
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.calls.length, 1);
});

Deno.test("unsplash: a response without urls.regular is an upstream error", async () => {
  const h = harness({ upstream: unsplashUpstream({ id: "x", urls: {} }) });
  const res = await h.request("/unsplash/random?query=x");
  assertEquals(res.status, 502);
  await res.body?.cancel();
  assertEquals(h.cacheWrites, []);
});

Deno.test("unsplash: query must be 1-100 chars and given once", async () => {
  const h = harness({ upstream: unsplashUpstream() });
  for (
    const q of ["", "query=", "query=%20%20", `query=${"a".repeat(101)}`, "query=a&query=b"]
  ) {
    const res = await h.request(`/unsplash/random?${q}`);
    assertEquals(res.status, 400, q);
    await res.body?.cancel();
  }
  const ok = await h.request(`/unsplash/random?query=${"a".repeat(100)}`);
  assertEquals(ok.status, 200);
  await ok.body?.cancel();
  assertEquals(normalizeQuery("  New\tYork  City "), "new york city");
});
