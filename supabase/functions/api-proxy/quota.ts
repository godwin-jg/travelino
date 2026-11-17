import { background, errorName, errorResponse, isAbort, nextUtcMidnight } from "./http.ts";
import type { Bucket, Ctx } from "./types.ts";

/** What each bucket's user-scope 429 message calls the feature. */
const BUCKET_LABEL: Record<Bucket, string> = {
  places_nearby: "place searches",
  places_details: "place details",
  places_autocomplete: "place suggestions",
  place_photo: "place photos",
  directions: "route calculations",
  distance_matrix: "travel time estimates",
  geocode: "location lookups",
  gemini_heavy: "AI trip planning",
  gemini_light: "AI assistant requests",
  unsplash: "destination photos",
  ai_plans: "AI trip plans",
};

/** Buckets whose user-scope 429 has its own wording (the app's upgrade sheet keys on the bucket). */
const USER_LIMIT_MESSAGE: Partial<Record<Bucket, string>> = {
  ai_plans: "You've used today's AI trip plans.",
};

export const BUSY_MESSAGE = "Travelino is busy right now. Please try again later.";

export function userLimitMessage(bucket: Bucket): string {
  return USER_LIMIT_MESSAGE[bucket] ??
    `You've reached today's limit for ${BUCKET_LABEL[bucket]}. It resets at midnight UTC.`;
}

/** The 429 for a refused charge: scope 'user' (this user's limit) or 'global'. */
function quotaExceeded(
  ctx: Ctx,
  bucket: Bucket,
  rawScope: string | null | undefined,
  rawResetsAt: string | null | undefined,
): Response {
  const scope = rawScope === "user" ? "user" : "global";
  let resetsAt = nextUtcMidnight(ctx.deps.now());
  if (rawResetsAt) {
    const parsed = new Date(rawResetsAt);
    if (!Number.isNaN(parsed.getTime())) resetsAt = parsed;
  }
  return errorResponse(
    429,
    "quota_exceeded",
    scope === "user" ? userLimitMessage(bucket) : BUSY_MESSAGE,
    { bucket, scope, resets_at: resetsAt.toISOString() },
  );
}

/**
 * Charges [units] to the caller's and the global daily counters. Returns null
 * when allowed, or the response to send (429 over quota / kill switch, 503 when
 * the quota store is unreachable: fail closed).
 */
export async function charge(ctx: Ctx, bucket: Bucket, units: number): Promise<Response | null> {
  ctx.bucket = bucket;
  let row;
  try {
    row = await ctx.deps.consumeQuota(ctx.userId, bucket, units);
  } catch (e) {
    console.error(`[api-proxy] quota check failed (${bucket}): ${errorName(e)}`);
    // Fail closed: no upstream call without a recorded charge.
    return errorResponse(503, "upstream_limited", BUSY_MESSAGE);
  }
  if (row?.allowed === true) return null;
  return quotaExceeded(ctx, bucket, row?.scope, row?.resets_at);
}

/**
 * Gives back units charged for a request the upstream failed: it answered with an
 * HTTP 5xx (Google doesn't bill those), or see [refundAfterFetchError].
 */
export function refund(ctx: Ctx, bucket: Bucket, units: number): Promise<void> {
  return background(ctx.deps, () => ctx.deps.consumeQuota(ctx.userId, bucket, -units));
}

/**
 * After the upstream fetch itself rejected ([error]): refunds only a connection
 * failure (DNS, connect, reset). Never a timeout or other abort: the upstream had
 * accepted the request and may bill it (a non-streaming Gemini call keeps
 * generating after we stop waiting), and the client controls how long a
 * generation takes, so refunding it would let slow requests bypass the daily caps.
 * Nor when the client itself went away.
 */
export async function refundAfterFetchError(
  ctx: Ctx,
  bucket: Bucket,
  units: number,
  error: unknown,
): Promise<void> {
  if (isAbort(error) || ctx.req.signal.aborted) return;
  await refund(ctx, bucket, units);
}

// ── AI plan sessions (bucket ai_plans) ────────────────────────────────────────

/** What a heavy Gemini request was charged in the ai_plans bucket. */
export interface PlanCharge {
  /** This request started the session (1 unit); false when it joined one. */
  started: boolean;
  sessionId: string | null;
}

/**
 * Charges the caller's AI plan session (public.consume_ai_plan_quota): a heavy
 * request starts a session (1 ai_plans unit) or joins the user's open one (0).
 * Returns the charge, or the response to send (429 bucket ai_plans, 503 when the
 * quota store is unreachable: fail closed).
 */
export async function chargePlanSession(ctx: Ctx): Promise<PlanCharge | Response> {
  ctx.bucket = "ai_plans";
  let row;
  try {
    row = await ctx.deps.consumePlanQuota(ctx.userId);
  } catch (e) {
    console.error(`[api-proxy] plan quota check failed: ${errorName(e)}`);
    return errorResponse(503, "upstream_limited", BUSY_MESSAGE);
  }
  if (row?.allowed !== true) return quotaExceeded(ctx, "ai_plans", row?.scope, row?.resets_at);
  return {
    started: row.units === 1,
    sessionId: typeof row.session_id === "string" ? row.session_id : null,
  };
}

/**
 * Gives back the session [plan] started when its request served nothing
 * (gemini_heavy refused it, or Gemini answered 5xx / the connection failed). The
 * database refunds only while nothing has joined the session. Awaited rather than
 * run after the response: the app retries at once, and the retry must find the
 * session closed (it then starts, and pays for, its own). Never rejects.
 */
export async function refundPlanSession(ctx: Ctx, plan: PlanCharge | null): Promise<void> {
  if (!plan?.started || !plan.sessionId) return;
  try {
    await ctx.deps.refundPlanQuota(ctx.userId, plan.sessionId);
  } catch (e) {
    console.error(`[api-proxy] plan refund failed: ${errorName(e)}`);
  }
}

/** [refundAfterFetchError]'s rule for the plan session: connection failures only. */
export async function refundPlanSessionAfterFetchError(
  ctx: Ctx,
  plan: PlanCharge | null,
  error: unknown,
): Promise<void> {
  if (isAbort(error) || ctx.req.signal.aborted) return;
  await refundPlanSession(ctx, plan);
}
