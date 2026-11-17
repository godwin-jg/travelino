/**
 * api-proxy: the only path from the app to Gemini, Google Maps web services and
 * Unsplash. Holds the keys, checks the signed-in user, enforces daily quotas.
 * Pure: everything outside the request comes in through [Deps].
 */
import { errorName, errorResponse, jsonResponse, notFound } from "./http.ts";
import { handleGemini } from "./routes/gemini.ts";
import { handleMaps } from "./routes/maps.ts";
import { handleUnsplash } from "./routes/unsplash.ts";
import type { Ctx, Deps, LogEntry } from "./types.ts";

export type { Deps } from "./types.ts";

const MAX_TOKEN_LENGTH = 16 * 1024;

const unauthenticated = () =>
  errorResponse(401, "unauthenticated", "Your session has expired. Please sign in again.");

export function bearerToken(header: string | null): string | null {
  const match = /^Bearer\s+(\S+)\s*$/i.exec(header ?? "");
  if (!match || match[1].length > MAX_TOKEN_LENGTH) return null;
  return match[1];
}

/**
 * The route path below the function name. Hosted functions see
 * `/api-proxy/<route>`; `/functions/v1/api-proxy/<route>` and a bare `/<route>`
 * are accepted too. Null when the path can't be decoded.
 */
export function routePath(pathname: string): string | null {
  const prefix = /^(?:\/functions\/v1)?\/api-proxy(?=\/|$)/.exec(pathname);
  const rest = prefix ? pathname.slice(prefix[0].length) : pathname;
  try {
    return decodeURIComponent(rest === "" ? "/" : rest);
  } catch {
    return null;
  }
}

function defaultLog(entry: LogEntry): void {
  console.log(JSON.stringify(entry));
}

async function dispatch(ctx: Ctx): Promise<Response> {
  const token = bearerToken(ctx.req.headers.get("authorization"));
  if (!token) return unauthenticated();
  let userId: string | null;
  try {
    userId = await ctx.deps.verifyUser(token);
  } catch (e) {
    console.error(`[api-proxy] sign-in check failed: ${errorName(e)}`);
    return errorResponse(
      502,
      "upstream_error",
      "Couldn't verify your sign-in right now. Please try again.",
    );
  }
  if (!userId) return unauthenticated();
  ctx.userId = userId;

  ctx.route = "not_found";
  const path = routePath(ctx.url.pathname);
  if (path === null) return notFound();

  if (path === "/health") {
    ctx.route = "health";
    if (ctx.req.method !== "GET") return notFound();
    return jsonResponse(200, { ok: true, user: userId });
  }

  return (await handleMaps(ctx, path)) ??
    (await handleGemini(ctx, path)) ??
    (await handleUnsplash(ctx, path)) ??
    notFound();
}

export async function handle(req: Request, deps: Deps): Promise<Response> {
  const started = performance.now();
  const ctx: Ctx = { req, url: new URL(req.url), userId: "", deps, route: "auth" };
  let res: Response;
  try {
    res = await dispatch(ctx);
  } catch (e) {
    console.error(`[api-proxy] unhandled error on ${ctx.route}: ${errorName(e)}`);
    res = errorResponse(502, "upstream_error", "Something went wrong. Please try again.");
  }
  // Route, bucket, status and latency only: never bodies, queries or coordinates.
  (deps.log ?? defaultLog)({
    route: ctx.route,
    bucket: ctx.bucket,
    status: res.status,
    ms: Math.round(performance.now() - started),
  });
  return res;
}
