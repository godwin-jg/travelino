// Shared fakes for the *_test.ts files. Not part of the deployed function.
import { handle } from "./handler.ts";
import type {
  Bucket,
  Deps,
  FetchFn,
  LogEntry,
  PlanQuotaRow,
  QuotaRow,
  UnsplashCacheEntry,
} from "./types.ts";

export const USER_ID = "11111111-2222-4333-8444-555555555555";
export const OTHER_USER_ID = "99999999-2222-4333-8444-555555555555";
export const GOOD_TOKEN = "good-user-token";
export const OTHER_TOKEN = "other-user-token";
/** verifyUser rejects (auth server down) for this token. */
export const BROKEN_TOKEN = "auth-down-token";

export const MAPS_KEY = "SERVER-MAPS-KEY-abc123";
export const GEMINI_KEY = "SERVER-GEMINI-KEY-def456";
export const UNSPLASH_KEY = "SERVER-UNSPLASH-KEY-ghi789";

export const DEFAULT_ENV: Record<string, string> = {
  GOOGLE_MAPS_API_KEY: MAPS_KEY,
  GEMINI_API_KEY: GEMINI_KEY,
  UNSPLASH_ACCESS_KEY: UNSPLASH_KEY,
};

export const RESETS_AT = "2026-11-18T00:00:00+00:00";

interface BucketConfig {
  perUser: number;
  global: number;
  enabled: boolean;
}

/** In-memory twin of public.consume_api_quota, seeded like api_quota_config. */
export class FakeQuota {
  config = new Map<string, BucketConfig>([
    ["places_nearby", { perUser: 150, global: 1500, enabled: true }],
    ["places_details", { perUser: 100, global: 3000, enabled: true }],
    ["places_autocomplete", { perUser: 200, global: 10000, enabled: true }],
    ["place_photo", { perUser: 300, global: 10000, enabled: true }],
    ["directions", { perUser: 40, global: 2000, enabled: true }],
    ["distance_matrix", { perUser: 300, global: 6000, enabled: true }],
    ["geocode", { perUser: 60, global: 3000, enabled: true }],
    ["gemini_heavy", { perUser: 15, global: 1000, enabled: true }],
    ["gemini_light", { perUser: 150, global: 10000, enabled: true }],
    ["unsplash", { perUser: 30, global: 1200, enabled: true }],
  ]);
  users = new Map<string, number>();
  globals = new Map<string, number>();
  calls: { userId: string; bucket: Bucket; units: number }[] = [];
  failure: Error | null = null;

  used(userId: string, bucket: Bucket): number {
    return this.users.get(`${userId}|${bucket}`) ?? 0;
  }

  consume(userId: string, bucket: Bucket, units: number): QuotaRow {
    this.calls.push({ userId, bucket, units });
    if (this.failure) throw this.failure;
    const cfg = this.config.get(bucket);
    const key = `${userId}|${bucket}`;
    const u = this.users.get(key) ?? 0;
    const g = this.globals.get(bucket) ?? 0;
    const row = (allowed: boolean, scope: string | null): QuotaRow => ({
      allowed,
      scope,
      user_used: this.users.get(key) ?? 0,
      user_limit: cfg?.perUser ?? 0,
      global_used: this.globals.get(bucket) ?? 0,
      global_limit: cfg?.global ?? 0,
      resets_at: RESETS_AT,
    });
    if (!cfg) return row(false, "global");
    if (units < 0) {
      this.users.set(key, Math.max(0, u + units));
      this.globals.set(bucket, Math.max(0, g + units));
      return row(true, null);
    }
    if (!cfg.enabled) return row(false, "global");
    if (u + units > cfg.perUser) return row(false, "user");
    if (g + units > cfg.global) return row(false, "global");
    this.users.set(key, u + units);
    this.globals.set(bucket, g + units);
    return row(true, null);
  }

  /** Net units currently charged to [bucket] for the test user. */
  net(bucket: Bucket): number {
    return this.used(USER_ID, bucket);
  }

  // ── AI plan sessions: twin of consume_ai_plan_quota / refund_ai_plan_quota ──
  // Kept apart from `calls` (consume_api_quota only); counters share `users`
  // and `globals` under the bucket "ai_plans".

  plan = { perUser: 5, global: 1000, enabled: true, minutes: 5, maxRequests: 4 };
  sessions = new Map<string, { id: string; last: number; requests: number }>();
  planCalls: { userId: string; allowed: boolean; units: number; sessionId: string | null }[] = [];
  planRefunds: { userId: string; sessionId: string; refunded: boolean }[] = [];
  planFailure: Error | null = null;
  /** The plan-session clock (the SQL function reads now()). */
  clock = new Date("2026-11-17T12:00:00Z");
  #seq = 0;

  consumePlan(userId: string): PlanQuotaRow {
    if (this.planFailure) throw this.planFailure;
    const key = `${userId}|ai_plans`;
    const now = this.clock.getTime();
    const result = (
      allowed: boolean,
      scope: string | null,
      units: number,
      sessionId: string | null,
    ) => {
      this.planCalls.push({ userId, allowed, units, sessionId });
      return {
        allowed,
        scope,
        used: this.users.get(key) ?? 0,
        limit: this.plan.perUser,
        resets_at: RESETS_AT,
        units,
        session_id: sessionId,
      };
    };
    const used = this.users.get(key) ?? 0;
    const global = this.globals.get("ai_plans") ?? 0;
    const open = this.sessions.get(userId);
    if (
      open && open.requests > 0 && open.requests < this.plan.maxRequests &&
      open.last > now - this.plan.minutes * 60_000
    ) {
      // Join: a zero-unit check.
      if (!this.plan.enabled || global > this.plan.global) return result(false, "global", 0, null);
      if (used > this.plan.perUser) return result(false, "user", 0, null);
      open.requests++;
      open.last = Math.max(open.last, now);
      return result(true, null, 0, open.id);
    }
    if (!this.plan.enabled) return result(false, "global", 0, null);
    if (used + 1 > this.plan.perUser) return result(false, "user", 0, null);
    if (global + 1 > this.plan.global) return result(false, "global", 0, null);
    this.users.set(key, used + 1);
    this.globals.set("ai_plans", global + 1);
    const id = `00000000-0000-4000-8000-${String(++this.#seq).padStart(12, "0")}`;
    this.sessions.set(userId, { id, last: now, requests: 1 });
    return result(true, null, 1, id);
  }

  refundPlan(userId: string, sessionId: string): boolean {
    if (this.planFailure) throw this.planFailure;
    const open = this.sessions.get(userId);
    const refunded = open !== undefined && open.id === sessionId && open.requests === 1;
    if (refunded) {
      this.sessions.delete(userId);
      const key = `${userId}|ai_plans`;
      this.users.set(key, Math.max(0, (this.users.get(key) ?? 0) - 1));
      this.globals.set("ai_plans", Math.max(0, (this.globals.get("ai_plans") ?? 0) - 1));
    }
    this.planRefunds.push({ userId, sessionId, refunded });
    return refunded;
  }

  /** ai_plans units (sessions started) currently charged to [userId]. */
  plans(userId = USER_ID): number {
    return this.used(userId, "ai_plans");
  }
}

export interface FetchCall {
  url: URL;
  method: string;
  headers: Headers;
  body: string | null;
  redirect: RequestRedirect | undefined;
}

export type Upstream = (call: FetchCall) => Response | Promise<Response>;

export interface HarnessOptions {
  /** Fake upstream; default answers 200 `{"status":"OK"}`. */
  upstream?: Upstream;
  /** Replaces the recording fake fetch entirely (e.g. to reach a local server). */
  fetch?: FetchFn;
  env?: Record<string, string | undefined>;
  now?: Date;
  quota?: FakeQuota;
}

export interface Harness {
  deps: Deps;
  quota: FakeQuota;
  calls: FetchCall[];
  cache: Map<string, UnsplashCacheEntry>;
  cacheWrites: string[];
  logs: LogEntry[];
  /** Calls the handler as the test user (or with [token]; null = no header). */
  request(
    path: string,
    init?: RequestInit & { token?: string | null; base?: string },
  ): Promise<Response>;
}

export function jsonOk(body: unknown, status = 200, headers: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=UTF-8", ...headers },
  });
}

export function harness(opts: HarnessOptions = {}): Harness {
  const quota = opts.quota ?? new FakeQuota();
  const calls: FetchCall[] = [];
  const cache = new Map<string, UnsplashCacheEntry>();
  const cacheWrites: string[] = [];
  const logs: LogEntry[] = [];
  const env = { ...DEFAULT_ENV, ...opts.env };
  const now = opts.now ?? new Date("2026-11-17T12:00:00Z");
  const upstream: Upstream = opts.upstream ?? (() => jsonOk({ status: "OK", results: [] }));

  const recordingFetch: FetchFn = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const body = init.body == null ? null : String(init.body);
    const call: FetchCall = {
      url,
      method: init.method ?? "GET",
      headers: new Headers(init.headers),
      body,
      redirect: init.redirect,
    };
    calls.push(call);
    return await upstream(call);
  };

  const deps: Deps = {
    fetch: opts.fetch ?? recordingFetch,
    verifyUser(token) {
      if (token === BROKEN_TOKEN) return Promise.reject(new Error("auth down"));
      if (token === GOOD_TOKEN) return Promise.resolve(USER_ID);
      if (token === OTHER_TOKEN) return Promise.resolve(OTHER_USER_ID);
      return Promise.resolve(null);
    },
    consumeQuota(userId, bucket, units) {
      try {
        return Promise.resolve(quota.consume(userId, bucket, units));
      } catch (e) {
        return Promise.reject(e);
      }
    },
    consumePlanQuota(userId) {
      try {
        return Promise.resolve(quota.consumePlan(userId));
      } catch (e) {
        return Promise.reject(e);
      }
    },
    refundPlanQuota(userId, sessionId) {
      try {
        return Promise.resolve(quota.refundPlan(userId, sessionId));
      } catch (e) {
        return Promise.reject(e);
      }
    },
    unsplashCache: {
      get: (key) => Promise.resolve(cache.get(key) ?? null),
      put: (key, photo) => {
        cacheWrites.push(key);
        cache.set(key, { photo, fetched_at: now.toISOString() });
        return Promise.resolve();
      },
    },
    env: { get: (name) => env[name] },
    now: () => now,
    log: (entry) => logs.push(entry),
  };

  return {
    deps,
    quota,
    calls,
    cache,
    cacheWrites,
    logs,
    request(path, init = {}) {
      const { token = GOOD_TOKEN, base = "http://localhost/api-proxy", ...rest } = init;
      const headers = new Headers(rest.headers);
      if (token !== null) headers.set("authorization", `Bearer ${token}`);
      headers.set("apikey", "anon-key");
      return handle(new Request(base + path, { ...rest, headers }), deps);
    },
  };
}

/** The `error` object of a proxy error response. */
export async function errorBody(res: Response): Promise<Record<string, unknown>> {
  const json = await res.json();
  return json.error as Record<string, unknown>;
}
