// AI plan sessions (bucket ai_plans, migration 036) on the heavy Gemini routes.
import { assert, assertEquals } from "@std/assert";
import { UpstreamTimeout } from "./http.ts";
import { FakeQuota, harness, jsonOk, OTHER_TOKEN, OTHER_USER_ID } from "./testing.ts";
import type { Upstream } from "./testing.ts";

const PLAN = "/gemini/v1beta/models/plan:generateContent";
const PLAN_BACKUP = "/gemini/v1beta/models/plan_backup:streamGenerateContent?alt=sse";
const WORKHORSE = "/gemini/v1beta/models/workhorse:generateContent";

const body = () =>
  JSON.stringify({ contents: [{ role: "user", parts: [{ text: "Plan a day in Kyoto" }] }] });

const okGemini = () => jsonOk({ candidates: [{ content: { parts: [{ text: "{}" }] } }] });

async function post(h: ReturnType<typeof harness>, path = PLAN, token?: string) {
  const res = await h.request(path, { method: "POST", body: body(), ...(token ? { token } : {}) });
  const status = res.status;
  const json = status === 200 ? null : await res.json();
  if (status === 200) await res.body?.cancel();
  return { status, error: json?.error as Record<string, unknown> | undefined };
}

const minutes = (q: FakeQuota, n: number) => {
  q.clock = new Date(q.clock.getTime() + n * 60_000);
};

Deno.test("plans: a heavy request starts a session; up to 4 within 5 min share it", async () => {
  const h = harness({ upstream: okGemini });
  for (let i = 0; i < 4; i++) {
    assertEquals((await post(h, i % 2 ? PLAN_BACKUP : PLAN)).status, 200);
    minutes(h.quota, 1);
  }
  assertEquals(h.quota.plans(), 1, "one plan session");
  assertEquals(h.quota.planCalls.map((c) => c.units), [1, 0, 0, 0]);
  assertEquals(new Set(h.quota.planCalls.map((c) => c.sessionId)).size, 1);
  // gemini_heavy still counts every request (the backstop).
  assertEquals(h.quota.net("gemini_heavy"), 4);

  // The 5th request: the session is full, a new one starts.
  assertEquals((await post(h)).status, 200);
  assertEquals(h.quota.plans(), 2);
  // More than 5 minutes after the last request: a new session too.
  minutes(h.quota, 6);
  assertEquals((await post(h)).status, 200);
  assertEquals(h.quota.plans(), 3);
  assertEquals(h.quota.net("gemini_heavy"), 6);
});

Deno.test("plans: light models never touch ai_plans; other users have their own sessions", async () => {
  const h = harness({ upstream: okGemini });
  assertEquals((await post(h, WORKHORSE)).status, 200);
  assertEquals((await post(h, "/gemini/v1beta/models/budget:generateContent")).status, 200);
  assertEquals(h.quota.planCalls.length, 0);
  assertEquals(h.quota.net("gemini_light"), 2);

  assertEquals((await post(h)).status, 200);
  assertEquals((await post(h, PLAN, OTHER_TOKEN)).status, 200);
  assertEquals(h.quota.plans(), 1);
  assertEquals(h.quota.plans(OTHER_USER_ID), 1);
});

Deno.test("plans: out of plan sessions -> 429 bucket ai_plans, nothing else charged or called", async () => {
  const h = harness({ upstream: okGemini });
  h.quota.plan.perUser = 2;
  for (let i = 0; i < 2; i++) {
    assertEquals((await post(h)).status, 200);
    minutes(h.quota, 10);
  }
  const heavyBefore = h.quota.net("gemini_heavy");
  const callsBefore = h.calls.length;
  const res = await post(h);
  assertEquals(res.status, 429);
  const err = res.error!;
  assertEquals(err.code, 429);
  assertEquals(err.status, "RESOURCE_EXHAUSTED");
  assertEquals(err.reason, "quota_exceeded");
  assertEquals(err.bucket, "ai_plans");
  assertEquals(err.scope, "user");
  assertEquals(err.message, "You've used today's AI trip plans.");
  assertEquals(err.resets_at, "2026-11-18T00:00:00.000Z");
  assertEquals(h.quota.net("gemini_heavy"), heavyBefore, "gemini_heavy not charged");
  assertEquals(h.calls.length, callsBefore, "Gemini not called");
  assertEquals(h.logs.at(-1)!.bucket, "ai_plans");
  assertEquals(h.logs.at(-1)!.status, 429);

  // Joining the last open session is still fine within its window.
  minutes(h.quota, -9);
  assertEquals((await post(h)).status, 200);
});

Deno.test("plans: kill switch or global cap on ai_plans -> 429 scope global with the busy message", async () => {
  const h = harness({ upstream: okGemini });
  h.quota.plan.enabled = false;
  const res = await post(h);
  assertEquals(res.status, 429);
  assertEquals(res.error!.bucket, "ai_plans");
  assertEquals(res.error!.scope, "global");
  assertEquals(res.error!.message, "Travelino is busy right now. Please try again later.");
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0);

  h.quota.plan.enabled = true;
  h.quota.plan.global = 0;
  const res2 = await post(h);
  assertEquals(res2.status, 429);
  assertEquals(res2.error!.scope, "global");
});

Deno.test("plans: plan store unreachable -> 503 fail closed, Gemini not called", async () => {
  const h = harness({ upstream: okGemini });
  h.quota.planFailure = new Error("db down");
  const res = await post(h);
  assertEquals(res.status, 503);
  assertEquals(res.error!.reason, "upstream_limited");
  assertEquals(h.calls.length, 0);
  assertEquals(h.quota.calls.length, 0, "gemini_heavy not charged either");
});

Deno.test("plans: gemini_heavy refusing a new session gives the plan unit back", async () => {
  const h = harness({ upstream: okGemini });
  h.quota.config.get("gemini_heavy")!.perUser = 1;
  assertEquals((await post(h)).status, 200);
  minutes(h.quota, 10);
  const res = await post(h);
  assertEquals(res.status, 429);
  assertEquals(res.error!.bucket, "gemini_heavy");
  assertEquals(
    res.error!.message,
    "You've reached today's limit for AI trip planning. It resets at midnight UTC.",
  );
  assertEquals(h.quota.plans(), 1, "the refused request's session was refunded");
  assertEquals(h.quota.planRefunds.map((r) => r.refunded), [true]);
  assertEquals(h.calls.length, 1);

  // A join that gemini_heavy refuses has no unit to give back.
  const h2 = harness({ upstream: okGemini });
  h2.quota.config.get("gemini_heavy")!.perUser = 1;
  assertEquals((await post(h2)).status, 200);
  assertEquals((await post(h2)).status, 429);
  assertEquals(h2.quota.plans(), 1);
  assertEquals(h2.quota.planRefunds.length, 0);
});

Deno.test("plans: Gemini 5xx on a session's first request refunds it; the retry pays for its own", async () => {
  const replies: Response[] = [
    jsonOk({ error: { code: 503, message: "overloaded", status: "UNAVAILABLE" } }, 503),
    okGemini(),
  ];
  const h = harness({ upstream: () => replies.shift() ?? okGemini() });
  const first = await post(h);
  assertEquals(first.status, 503);
  assertEquals(h.quota.plans(), 0, "refunded");
  assertEquals(h.quota.net("gemini_heavy"), 0, "gemini_heavy refunded as before");
  // The refund ran before the response, so the app's immediate retry starts a
  // fresh session instead of joining the refunded one for free.
  assertEquals((await post(h, PLAN_BACKUP)).status, 200);
  assertEquals(h.quota.plans(), 1);
  assertEquals(h.quota.planCalls.map((c) => c.units), [1, 1]);
});

Deno.test("plans: a failed request that joined a session refunds nothing; the session served others", async () => {
  let fail = false;
  const upstream: Upstream = () =>
    fail ? jsonOk({ error: { code: 500, message: "x", status: "INTERNAL" } }, 500) : okGemini();
  const h = harness({ upstream });
  assertEquals((await post(h)).status, 200);
  fail = true;
  assertEquals((await post(h)).status, 500);
  assertEquals(h.quota.plans(), 1);
  assertEquals(h.quota.planRefunds.length, 0);
  assertEquals(
    h.quota.net("gemini_heavy"),
    1,
    "the failed request's gemini_heavy unit is refunded as before",
  );
});

Deno.test("plans: a connection failure refunds the new session; a timeout or a client hang-up does not", async () => {
  let failure: unknown = new TypeError("error sending request: connection reset");
  const h = harness({ upstream: () => Promise.reject(failure) });
  assertEquals((await post(h)).status, 502);
  assertEquals(h.quota.plans(), 0, "connection failure: refunded");

  failure = new UpstreamTimeout();
  assertEquals((await post(h)).status, 502);
  assertEquals(h.quota.plans(), 1, "timeout: Google may bill it, the session stays charged");

  const client = new AbortController();
  const h2 = harness({
    upstream: () => {
      client.abort();
      return Promise.reject(new TypeError("connection reset"));
    },
  });
  const res = await h2.request(PLAN, { method: "POST", body: body(), signal: client.signal });
  assertEquals(res.status, 502);
  await res.body?.cancel();
  assertEquals(h2.quota.plans(), 1, "the client went away: no refund");
});

Deno.test("plans: a refund that fails is logged, never turns into an error response", async () => {
  const h = harness({ upstream: () => jsonOk({ error: { code: 500, status: "INTERNAL" } }, 500) });
  h.deps.refundPlanQuota = () => Promise.reject(new Error("db down"));
  const res = await post(h);
  assertEquals(res.status, 500, "Google's 5xx passes through unchanged");
});

Deno.test("plans: maps and unsplash routes never touch ai_plans", async () => {
  const h = harness();
  const nearby = await h.request("/maps/place/nearbysearch/json?location=1,2&radius=100");
  assertEquals(nearby.status, 200);
  await nearby.body?.cancel();
  const geo = await h.request("/maps/geocode/json?latlng=1,2");
  await geo.body?.cancel();
  assertEquals(h.quota.planCalls.length, 0);
  assert(h.quota.calls.every((c) => c.bucket !== "ai_plans"));
});
