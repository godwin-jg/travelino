/** Quota buckets. Must match the rows seeded in public.api_quota_config. */
export type Bucket =
  | "places_nearby"
  | "places_details"
  | "places_autocomplete"
  | "place_photo"
  | "directions"
  | "distance_matrix"
  | "geocode"
  | "gemini_heavy"
  | "gemini_light"
  | "unsplash"
  | "ai_plans";

/** One row of `public.consume_api_quota(p_user_id, p_bucket, p_units)`. */
export interface QuotaRow {
  allowed: boolean;
  /** 'user' | 'global' when not allowed; null/undefined when allowed. */
  scope?: string | null;
  user_used?: number | null;
  user_limit?: number | null;
  global_used?: number | null;
  global_limit?: number | null;
  /** ISO timestamp of the next reset (midnight UTC). */
  resets_at?: string | null;
}

/**
 * One row of `public.consume_ai_plan_quota(p_user_id)` (migration 036): the
 * `ai_plans` bucket, charged once per plan session.
 */
export interface PlanQuotaRow {
  allowed: boolean;
  /** 'user' | 'global' when not allowed. */
  scope?: string | null;
  used?: number | null;
  limit?: number | null;
  resets_at?: string | null;
  /** 1 when this request started a session, 0 when it joined one (or was refused). */
  units?: number | null;
  /** The session the request belongs to; null when refused. */
  session_id?: string | null;
}

/** The subset of an Unsplash photo the app reads (same shape as Unsplash's API). */
export interface UnsplashPhoto {
  urls: { regular: string };
  user: { name: string | null; links: { html: string | null } };
  links: { html: string | null };
}

export interface UnsplashCacheEntry {
  photo: UnsplashPhoto;
  /** When the photo was fetched from Unsplash (ISO timestamp or Date). */
  fetched_at: string | Date;
}

export interface UnsplashCache {
  get(queryKey: string): Promise<UnsplashCacheEntry | null>;
  put(queryKey: string, photo: UnsplashPhoto): Promise<void>;
}

/** Read-only environment, `Deno.env` satisfies it. */
export interface Env {
  get(name: string): string | undefined;
}

/** What the proxy logs per request. Never request bodies, queries or coordinates. */
export interface LogEntry {
  route: string;
  bucket?: Bucket;
  status: number;
  ms: number;
}

export type FetchFn = (input: string | URL | Request, init?: RequestInit) => Promise<Response>;

/** Everything `handle` touches outside the request, injectable for tests. */
export interface Deps {
  fetch: FetchFn;
  /**
   * Verifies a Supabase access token. Resolves to the user id, or null when the
   * token is missing, invalid, expired or not a signed-in user's. Rejects only
   * when verification itself could not run (auth server unreachable).
   */
  verifyUser(token: string): Promise<string | null>;
  /** Calls public.consume_api_quota. Negative units refund. Rejects on DB errors. */
  consumeQuota(userId: string, bucket: Bucket, units: number): Promise<QuotaRow>;
  /**
   * Calls public.consume_ai_plan_quota: starts (1 unit) or joins (0 units) the
   * user's AI plan session. Rejects on DB errors.
   */
  consumePlanQuota(userId: string): Promise<PlanQuotaRow>;
  /**
   * Calls public.refund_ai_plan_quota: gives back a session start that served
   * nothing. Resolves to whether it refunded. Rejects on DB errors.
   */
  refundPlanQuota(userId: string, sessionId: string): Promise<boolean>;
  unsplashCache: UnsplashCache;
  env: Env;
  now(): Date;
  /** Defaults to one JSON line on console.log. */
  log?(entry: LogEntry): void;
  /**
   * Runs work after the response is sent (EdgeRuntime.waitUntil). When absent the
   * handler awaits the work before responding.
   */
  waitUntil?(promise: Promise<unknown>): void;
}

/** Per-request state shared by the route handlers. */
export interface Ctx {
  req: Request;
  url: URL;
  userId: string;
  deps: Deps;
  /** Set by the route for logging. */
  route: string;
  bucket?: Bucket;
}
