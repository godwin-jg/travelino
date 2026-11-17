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
};

export const BUSY_MESSAGE = "Travelino is busy right now. Please try again later.";

export function userLimitMessage(bucket: Bucket): string {
  return `You've reached today's limit for ${BUCKET_LABEL[bucket]}. It resets at midnight UTC.`;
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

  const scope = row?.scope === "user" ? "user" : "global";
  let resetsAt = nextUtcMidnight(ctx.deps.now());
  if (row?.resets_at) {
    const parsed = new Date(row.resets_at);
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
