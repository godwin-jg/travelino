import type { Deps } from "./types.ts";

/** The contract's reasons; the app's ApiProxy.errorFromBody recognizes exactly these. */
export type ErrorReason =
  | "unauthenticated"
  | "quota_exceeded"
  | "bad_request"
  | "not_found"
  | "too_large"
  | "upstream_error"
  | "upstream_limited"
  | "not_configured";

const GOOGLE_STATUS: Record<number, string> = {
  400: "INVALID_ARGUMENT",
  401: "UNAUTHENTICATED",
  403: "PERMISSION_DENIED",
  404: "NOT_FOUND",
  413: "INVALID_ARGUMENT",
  429: "RESOURCE_EXHAUSTED",
  500: "INTERNAL",
  502: "UNAVAILABLE",
  503: "UNAVAILABLE",
  504: "DEADLINE_EXCEEDED",
};

export function googleStatus(code: number): string {
  return GOOGLE_STATUS[code] ?? (code >= 500 ? "UNAVAILABLE" : "UNKNOWN");
}

export const NO_STORE = "no-store";

export function jsonResponse(
  status: number,
  body: unknown,
  headers: Record<string, string> = {},
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": NO_STORE,
      ...headers,
    },
  });
}

/**
 * Google-style error body, so the Gemini SDK surfaces `message`:
 * `{"error":{"code":..,"status":"..","message":"..","reason":"..", ...extra}}`.
 */
export function errorResponse(
  code: number,
  reason: ErrorReason,
  message: string,
  extra: Record<string, unknown> = {},
): Response {
  return jsonResponse(code, {
    error: { ...extra, code, status: googleStatus(code), message, reason },
  });
}

export const badRequest = (message: string) => errorResponse(400, "bad_request", message);

export const notFound = (message = "Not found.") => errorResponse(404, "not_found", message);

export const notConfigured = () =>
  errorResponse(503, "not_configured", "This feature isn't available right now.");

export const upstreamError = () =>
  errorResponse(
    502,
    "upstream_error",
    "The service didn't respond. Please try again in a moment.",
  );

/** Thrown when the upstream did not answer in time. */
export class UpstreamTimeout extends Error {
  constructor() {
    super("upstream timeout");
    this.name = "UpstreamTimeout";
  }
}

/**
 * fetch with a deadline for the response HEADERS only: once the upstream starts
 * answering, the body (e.g. an SSE stream) is no longer subject to the timer.
 * Past the deadline it always rejects with UpstreamTimeout, whatever the fetch
 * implementation rejects with on abort (or if it ignores the signal).
 */
export async function fetchWithTimeout(
  deps: Deps,
  url: string,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timedOut = new Promise<never>((_, reject) => {
    timer = setTimeout(() => {
      const reason = new UpstreamTimeout();
      controller.abort(reason);
      reject(reason);
    }, timeoutMs);
  });
  try {
    return await Promise.race([
      deps.fetch(url, { ...init, signal: controller.signal }),
      timedOut,
    ]);
  } catch (e) {
    if (controller.signal.reason instanceof UpstreamTimeout) throw controller.signal.reason;
    throw e;
  } finally {
    clearTimeout(timer);
  }
}

/**
 * True for an aborted fetch: our own UpstreamTimeout, or an AbortError /
 * TimeoutError from the runtime. The request may well have reached the upstream.
 */
export function isAbort(e: unknown): boolean {
  if (e instanceof UpstreamTimeout) return true;
  const name = typeof e === "object" && e !== null ? (e as { name?: unknown }).name : undefined;
  return name === "AbortError" || name === "TimeoutError";
}

/** Releases an upstream body we are not going to forward. */
export async function discardBody(res: Response): Promise<void> {
  try {
    await res.body?.cancel();
  } catch {
    // Already consumed or closed.
  }
}

export class BodyTooLarge extends Error {
  constructor() {
    super("body too large");
    this.name = "BodyTooLarge";
  }
}

/** Reads the request body, rejecting with BodyTooLarge past [limit] bytes. */
export async function readBodyLimited(req: Request, limit: number): Promise<Uint8Array> {
  const declared = req.headers.get("content-length");
  if (declared !== null && Number(declared) > limit) {
    await req.body?.cancel().catch(() => {});
    throw new BodyTooLarge();
  }
  if (!req.body) return new Uint8Array(0);
  const reader = req.body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  while (true) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.byteLength;
    if (total > limit) {
      await reader.cancel().catch(() => {});
      throw new BodyTooLarge();
    }
    chunks.push(value);
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const chunk of chunks) {
    out.set(chunk, offset);
    offset += chunk.byteLength;
  }
  return out;
}

/**
 * Runs [work] after the response when the runtime supports it, otherwise
 * awaits it. Never rejects.
 */
export async function background(deps: Deps, work: () => Promise<unknown>): Promise<void> {
  const safe = (async () => {
    try {
      await work();
    } catch (e) {
      console.error(`[api-proxy] background task failed: ${errorName(e)}`);
    }
  })();
  if (deps.waitUntil) {
    deps.waitUntil(safe);
  } else {
    await safe;
  }
}

/** An error whose message is safe to log (no URLs, keys, user data). */
export class SafeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SafeError";
  }
}

/**
 * An error's class name only (plus the message of a SafeError): other messages may
 * carry URLs, and so keys or coordinates.
 */
export function errorName(e: unknown): string {
  if (e instanceof SafeError) return `${e.name}: ${e.message}`;
  return e instanceof Error ? e.name : typeof e;
}

/** Next 00:00 UTC after [now]. */
export function nextUtcMidnight(now: Date): Date {
  return new Date(Date.UTC(now.getUTCFullYear(), now.getUTCMonth(), now.getUTCDate() + 1));
}
