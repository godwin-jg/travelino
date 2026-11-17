import {
  background,
  badRequest,
  discardBody,
  errorResponse,
  fetchWithTimeout,
  jsonResponse,
  notConfigured,
  notFound,
  upstreamError,
} from "../http.ts";
import { charge, refund, refundAfterFetchError } from "../quota.ts";
import type { Ctx, Deps, UnsplashCacheEntry, UnsplashPhoto } from "../types.ts";

export const UNSPLASH_RANDOM = "https://api.unsplash.com/photos/random";
const UNSPLASH_HOST = "api.unsplash.com";
const UNSPLASH_TIMEOUT_MS = 10_000;
export const UNSPLASH_CACHE_TTL_MS = 24 * 60 * 60 * 1000;
export const MAX_QUERY_CHARS = 100;

/** Cache key: one photo per query regardless of case or spacing. */
export function normalizeQuery(query: string): string {
  return query.trim().toLowerCase().replace(/\s+/g, " ");
}

const str = (v: unknown): string | null => (typeof v === "string" ? v : null);

const rec = (v: unknown): Record<string, unknown> =>
  typeof v === "object" && v !== null ? v as Record<string, unknown> : {};

/** The subset of an Unsplash photo the app reads, or null when it has no usable image. */
export function toPhoto(data: unknown): UnsplashPhoto | null {
  const d = rec(data);
  const regular = str(rec(d.urls).regular);
  if (!regular || !regular.startsWith("https://")) return null;
  const user = rec(d.user);
  return {
    urls: { regular },
    user: { name: str(user.name), links: { html: str(rec(user.links).html) } },
    links: { html: str(rec(d.links).html) },
  };
}

function isFresh(entry: UnsplashCacheEntry, now: Date): boolean {
  const fetched = new Date(entry.fetched_at).getTime();
  return Number.isFinite(fetched) && now.getTime() - fetched < UNSPLASH_CACHE_TTL_MS;
}

/** Unsplash API guideline: hit download_location when a photo is used. */
async function triggerDownload(deps: Deps, location: string, accessKey: string): Promise<void> {
  let url: URL;
  try {
    url = new URL(location);
  } catch {
    return;
  }
  // Only ever send our key back to Unsplash's API host.
  if (url.protocol !== "https:" || url.hostname !== UNSPLASH_HOST) return;
  const res = await fetchWithTimeout(deps, url.toString(), {
    method: "GET",
    headers: { authorization: `Client-ID ${accessKey}`, "accept-version": "v1" },
  }, UNSPLASH_TIMEOUT_MS);
  await discardBody(res);
}

/** Handles /unsplash/random; null when [path] is not it. */
export async function handleUnsplash(ctx: Ctx, path: string): Promise<Response | null> {
  if (path !== "/unsplash/random") return null;
  ctx.route = "unsplash/random";
  ctx.bucket = "unsplash";
  if (ctx.req.method !== "GET") return notFound();

  const queries = ctx.url.searchParams.getAll("query");
  if (queries.length !== 1) return badRequest("Exactly one query is required.");
  const queryKey = normalizeQuery(queries[0]);
  const length = [...queryKey].length;
  if (length < 1 || length > MAX_QUERY_CHARS) {
    return badRequest(`query must be 1 to ${MAX_QUERY_CHARS} characters.`);
  }

  const { deps } = ctx;
  try {
    const hit = await deps.unsplashCache.get(queryKey);
    const photo = hit && isFresh(hit, deps.now()) ? toPhoto(hit.photo) : null;
    if (photo) return jsonResponse(200, photo);
  } catch {
    console.error("[api-proxy] unsplash cache read failed");
  }

  const accessKey = deps.env.get("UNSPLASH_ACCESS_KEY")?.trim();
  if (!accessKey) return notConfigured();

  const denied = await charge(ctx, "unsplash", 1);
  if (denied) return denied;

  const upstream = new URL(UNSPLASH_RANDOM);
  upstream.searchParams.set("query", queryKey);
  upstream.searchParams.set("orientation", "landscape");
  let res: Response;
  try {
    res = await fetchWithTimeout(deps, upstream.toString(), {
      method: "GET",
      headers: { authorization: `Client-ID ${accessKey}`, "accept-version": "v1" },
    }, UNSPLASH_TIMEOUT_MS);
  } catch (e) {
    // A timeout stays charged: Unsplash may have counted it against the rate limit.
    await refundAfterFetchError(ctx, "unsplash", 1, e);
    return upstreamError();
  }

  if (res.status === 401 || res.status === 403 || res.status === 429) {
    await discardBody(res);
    return errorResponse(
      503,
      "upstream_limited",
      "Photos are temporarily unavailable. Please try again later.",
    );
  }
  if (res.status === 404) {
    await discardBody(res);
    return notFound("No photo found for that search.");
  }
  if (!res.ok) {
    await discardBody(res);
    if (res.status >= 500) await refund(ctx, "unsplash", 1);
    return upstreamError();
  }

  let data: unknown;
  try {
    data = await res.json();
  } catch {
    return upstreamError();
  }
  const photo = toPhoto(data);
  if (!photo) return upstreamError();

  const downloadLocation = str(rec(rec(data).links).download_location);
  if (downloadLocation) {
    await background(deps, () => triggerDownload(deps, downloadLocation, accessKey));
  }
  await background(deps, () => deps.unsplashCache.put(queryKey, photo));
  return jsonResponse(200, photo);
}
