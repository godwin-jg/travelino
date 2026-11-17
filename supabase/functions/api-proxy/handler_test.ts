import { assert, assertEquals, assertMatch, assertStringIncludes } from "@std/assert";
import { bearerToken, routePath } from "./handler.ts";
import { UpstreamTimeout } from "./http.ts";
import {
  BROKEN_TOKEN,
  errorBody,
  FakeQuota,
  GOOD_TOKEN,
  harness,
  jsonOk,
  MAPS_KEY,
  OTHER_TOKEN,
  OTHER_USER_ID,
  RESETS_AT,
  USER_ID,
} from "./testing.ts";

const NEARBY = "/maps/place/nearbysearch/json?location=48.85,2.35&radius=5000&type=museum";

// --- auth ------------------------------------------------------------------

Deno.test("auth: missing Authorization header -> 401, nothing charged or called", async () => {
  const h = harness();
  const res = await h.request(NEARBY, { token: null });
  assertEquals(res.status, 401);
  const err = await errorBody(res);
  assertEquals(err.code, 401);
  assertEquals(err.status, "UNAUTHENTICATED");
  assertEquals(err.reason, "unauthenticated");
  assertEquals(typeof err.message, "string");
  assertEquals(h.quota.calls.length, 0);
  assertEquals(h.calls.length, 0);
});

Deno.test("auth: invalid / expired token -> 401", async () => {
  const h = harness();
  for (const token of ["not-a-user", "Bearer"]) {
    const res = await h.request("/health", { token });
    assertEquals(res.status, 401);
    assertEquals((await errorBody(res)).reason, "unauthenticated");
  }
  // Not a Bearer scheme at all.
  const res = await h.request("/health", { token: null, headers: { authorization: "Basic abc" } });
  assertEquals(res.status, 401);
  await res.body?.cancel();
  assertEquals(h.calls.length, 0);
});

Deno.test("auth: sign-in check unavailable -> 502, not 401 (the app must not sign out)", async () => {
  const h = harness();
  const res = await h.request("/health", { token: BROKEN_TOKEN });
  assertEquals(res.status, 502);
  assertEquals((await errorBody(res)).reason, "upstream_error");
});

Deno.test("auth: unknown routes need a user too", async () => {
  const h = harness();
  const res = await h.request("/nope", { token: null });
  assertEquals(res.status, 401);
  await res.body?.cancel();
});

Deno.test("bearerToken parses only Bearer tokens", () => {
  assertEquals(bearerToken("Bearer abc.def"), "abc.def");
  assertEquals(bearerToken("bearer abc"), "abc");
  assertEquals(bearerToken("Bearer "), null);
  assertEquals(bearerToken("Token abc"), null);
  assertEquals(bearerToken(null), null);
});

// --- routing ---------------------------------------------------------------

Deno.test("health returns the verified user id, uses no quota", async () => {
  const h = harness();
  const res = await h.request("/health");
  assertEquals(res.status, 200);
  assertEquals(await res.json(), { ok: true, user: USER_ID });
  const other = await h.request("/health", { token: OTHER_TOKEN });
  assertEquals((await other.json()).user, OTHER_USER_ID);
  assertEquals(h.quota.calls.length, 0);
});

Deno.test("routing: hosted, /functions/v1 and bare prefixes all resolve", async () => {
  const h = harness();
  for (const base of ["http://x/api-proxy", "http://x/functions/v1/api-proxy", "http://x"]) {
    const res = await h.request("/health", { base });
    assertEquals(res.status, 200, base);
    await res.body?.cancel();
  }
  assertEquals(routePath("/api-proxy"), "/");
  assertEquals(routePath("/api-proxy/maps/geocode/json"), "/maps/geocode/json");
  assertEquals(routePath("/api-proxyX/health"), "/api-proxyX/health");
});

Deno.test("routing: unknown route or wrong method -> 404 not_found", async () => {
  const h = harness();
  for (
    const [path, method] of [
      ["/maps/place/textsearch/json", "GET"],
      ["/maps/geocode/json?latlng=1,2", "POST"],
      ["/health", "POST"],
      ["/gemini/v1beta/models/plan:generateContent", "GET"],
      ["/gemini/v1beta/models/plan:countTokens", "POST"],
      ["/unsplash/random?query=x", "DELETE"],
      ["/", "GET"],
    ]
  ) {
    const res = await h.request(path, { method });
    assertEquals(res.status, 404, `${method} ${path}`);
    const err = await errorBody(res);
    assertEquals(err.reason, "not_found");
    assertEquals(err.status, "NOT_FOUND");
  }
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);
});

// --- quotas ----------------------------------------------------------------

Deno.test("quota: user limit -> 429 RESOURCE_EXHAUSTED scope user, upstream not called", async () => {
  const quota = new FakeQuota();
  quota.config.get("places_nearby")!.perUser = 2;
  const h = harness({ quota });
  for (let i = 0; i < 2; i++) {
    const ok = await h.request(NEARBY);
    assertEquals(ok.status, 200);
    await ok.body?.cancel();
  }
  const res = await h.request(NEARBY);
  assertEquals(res.status, 429);
  const err = await errorBody(res);
  assertEquals(err.code, 429);
  assertEquals(err.status, "RESOURCE_EXHAUSTED");
  assertEquals(err.reason, "quota_exceeded");
  assertEquals(err.bucket, "places_nearby");
  assertEquals(err.scope, "user");
  assertEquals(err.resets_at, new Date(RESETS_AT).toISOString());
  assertEquals(
    err.message,
    "You've reached today's limit for place searches. It resets at midnight UTC.",
  );
  assertEquals(h.calls.length, 2);

  // Another user still has their own allowance.
  const other = await h.request(NEARBY, { token: OTHER_TOKEN });
  assertEquals(other.status, 200);
  await other.body?.cancel();
});

Deno.test("quota: global limit -> 429 scope global with the busy message", async () => {
  const quota = new FakeQuota();
  quota.config.get("geocode")!.global = 1;
  const h = harness({ quota });
  const first = await h.request("/maps/geocode/json?latlng=1,2", { token: OTHER_TOKEN });
  assertEquals(first.status, 200);
  await first.body?.cancel();
  const res = await h.request("/maps/geocode/json?latlng=1,2");
  assertEquals(res.status, 429);
  const err = await errorBody(res);
  assertEquals(err.scope, "global");
  assertEquals(err.bucket, "geocode");
  assertEquals(err.message, "Travelino is busy right now. Please try again later.");
  assertMatch(String(err.resets_at), /^\d{4}-\d\d-\d\dT00:00:00\.000Z$/);
});

Deno.test("quota: kill switch (enabled=false) -> every request 429 global", async () => {
  const quota = new FakeQuota();
  quota.config.get("gemini_heavy")!.enabled = false;
  const h = harness({ quota });
  const res = await h.request("/gemini/v1beta/models/plan:generateContent", {
    method: "POST",
    body: JSON.stringify({ contents: [{ role: "user", parts: [{ text: "hi" }] }] }),
  });
  assertEquals(res.status, 429);
  const err = await errorBody(res);
  assertEquals(err.scope, "global");
  assertEquals(err.bucket, "gemini_heavy");
  assertEquals(h.calls.length, 0);
});

Deno.test("quota: a missing resets_at falls back to the next UTC midnight", async () => {
  const h = harness({ now: new Date("2026-11-17T23:59:59Z") });
  h.deps.consumeQuota = () => Promise.resolve({ allowed: false, scope: "user" });
  const res = await h.request(NEARBY);
  const err = await errorBody(res);
  assertEquals(err.resets_at, "2026-11-18T00:00:00.000Z");
});

Deno.test("quota: store unreachable -> 503 fail closed, upstream not called", async () => {
  const quota = new FakeQuota();
  quota.failure = new Error("db down");
  const h = harness({ quota });
  const res = await h.request(NEARBY);
  assertEquals(res.status, 503);
  const err = await errorBody(res);
  assertEquals(err.reason, "upstream_limited");
  assertEquals(err.message, "Travelino is busy right now. Please try again later.");
  assertEquals(h.calls.length, 0);
});

Deno.test("quota: upstream 5xx passes through and refunds the units", async () => {
  const h = harness({
    upstream: () => jsonOk({ status: "UNKNOWN_ERROR" }, 500),
  });
  const res = await h.request(NEARBY);
  assertEquals(res.status, 500);
  assertEquals(await res.json(), { status: "UNKNOWN_ERROR" });
  assertEquals(h.quota.calls.map((c) => c.units), [1, -1]);
  assertEquals(h.quota.net("places_nearby"), 0);
});

Deno.test("quota: upstream network error -> 502 upstream_error and refund", async () => {
  const h = harness({ upstream: () => Promise.reject(new TypeError("connection reset")) });
  const res = await h.request("/maps/distancematrix/json?origins=1,2&destinations=3,4|5,6");
  assertEquals(res.status, 502);
  const err = await errorBody(res);
  assertEquals(err.reason, "upstream_error");
  assertEquals(err.status, "UNAVAILABLE");
  assertEquals(h.quota.calls.map((c) => c.units), [2, -2]);
  assertEquals(h.quota.net("distance_matrix"), 0);
});

Deno.test("quota: an upstream timeout -> 502 upstream_error, still charged", async () => {
  // Google may have served and billed the request; refunding would let slow calls
  // run past the daily caps.
  const h = harness({ upstream: () => Promise.reject(new UpstreamTimeout()) });
  const res = await h.request("/maps/distancematrix/json?origins=1,2&destinations=3,4|5,6");
  assertEquals(res.status, 502);
  assertEquals((await errorBody(res)).reason, "upstream_error");
  assertEquals(h.quota.calls.map((c) => c.units), [2]);
  assertEquals(h.quota.net("distance_matrix"), 2);

  const photo = await h.request("/maps/place/photo?photo_reference=abc");
  assertEquals(photo.status, 502);
  await photo.body?.cancel();
  assertEquals(h.quota.net("place_photo"), 1);
});

Deno.test("quota: upstream 4xx / Maps error status is charged, not refunded", async () => {
  const h = harness({ upstream: () => jsonOk({ status: "OVER_QUERY_LIMIT" }) });
  const res = await h.request(NEARBY);
  assertEquals(res.status, 200);
  assertEquals((await res.json()).status, "OVER_QUERY_LIMIT");
  assertEquals(h.quota.calls.map((c) => c.units), [1]);
});

Deno.test("refunds use waitUntil when the runtime offers it", async () => {
  const pending: Promise<unknown>[] = [];
  const h = harness({ upstream: () => jsonOk({}, 503) });
  h.deps.waitUntil = (p) => pending.push(p);
  const res = await h.request(NEARBY);
  assertEquals(res.status, 503);
  await res.body?.cancel();
  assertEquals(pending.length, 1);
  await Promise.all(pending);
  assertEquals(h.quota.net("places_nearby"), 0);
});

Deno.test("missing server key -> 503 not_configured, nothing charged", async () => {
  const h = harness({ env: { GOOGLE_MAPS_API_KEY: undefined } });
  const res = await h.request(NEARBY);
  assertEquals(res.status, 503);
  assertEquals((await errorBody(res)).reason, "not_configured");
  assertEquals(h.quota.calls.length, 0);
  assertEquals(h.calls.length, 0);
});

// --- logging ---------------------------------------------------------------

Deno.test("logs carry route, bucket, status and latency only", async () => {
  const h = harness();
  const res = await h.request(NEARBY);
  await res.body?.cancel();
  assertEquals(h.logs.length, 1);
  const entry = h.logs[0];
  assertEquals(Object.keys(entry).sort(), ["bucket", "ms", "route", "status"]);
  assertEquals(entry.route, "maps/place/nearbysearch");
  assertEquals(entry.bucket, "places_nearby");
  assertEquals(entry.status, 200);
  const line = JSON.stringify(h.logs);
  for (const secret of ["48.85", "2.35", MAPS_KEY, GOOD_TOKEN, USER_ID]) {
    assert(!line.includes(secret), `log leaked ${secret}`);
  }
});

Deno.test("error bodies never echo the server key", async () => {
  const h = harness({
    upstream: () => jsonOk({ status: "REQUEST_DENIED", error_message: `bad key ${MAPS_KEY}` }),
  });
  const res = await h.request(NEARBY);
  const text = await res.text();
  assert(!text.includes(MAPS_KEY));
  assertStringIncludes(text, "[redacted]");
});
