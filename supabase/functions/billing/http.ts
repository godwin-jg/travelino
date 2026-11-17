/** HTTP helpers shared by the billing and billing-rtdn functions. */
import type { FetchFn } from "./types.ts";

/** The reasons the app's billing client recognizes (docs/monetization.md). */
export type ErrorReason =
  | "unauthenticated"
  | "bad_request"
  | "not_found"
  | "too_large"
  | "invalid_purchase"
  | "other_account"
  | "quota_exceeded"
  | "upstream_error"
  | "upstream_limited"
  | "not_configured";

const GOOGLE_STATUS: Record<number, string> = {
  400: "INVALID_ARGUMENT",
  401: "UNAUTHENTICATED",
  403: "PERMISSION_DENIED",
  404: "NOT_FOUND",
  409: "ALREADY_EXISTS",
  413: "INVALID_ARGUMENT",
  429: "RESOURCE_EXHAUSTED",
  500: "INTERNAL",
  502: "UNAVAILABLE",
  503: "UNAVAILABLE",
};

export function googleStatus(code: number): string {
  return GOOGLE_STATUS[code] ?? (code >= 500 ? "UNAVAILABLE" : "UNKNOWN");
}

export function jsonResponse(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

/** Google-style error body, like the api-proxy's: `{"error":{code,status,message,reason,...}}`. */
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
export const notFound = () => errorResponse(404, "not_found", "Not found.");
export const notConfigured = () =>
  errorResponse(
    503,
    "not_configured",
    "Purchases aren't available right now. Please try again later.",
  );
export const upstreamError = () =>
  errorResponse(502, "upstream_error", "Google Play didn't respond. Please try again in a moment.");
export const busy = () =>
  errorResponse(503, "upstream_limited", "Travelino is busy right now. Please try again later.");

/** An error whose message is safe to log (no tokens, keys or user data). */
export class SafeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SafeError";
  }
}

/** An error's class name only (plus a SafeError's message). */
export function errorName(e: unknown): string {
  if (e instanceof SafeError) return `${e.name}: ${e.message}`;
  return e instanceof Error ? e.name : typeof e;
}

const MAX_TOKEN_LENGTH = 16 * 1024;

export function bearerToken(header: string | null): string | null {
  const match = /^Bearer\s+(\S+)\s*$/i.exec(header ?? "");
  if (!match || match[1].length > MAX_TOKEN_LENGTH) return null;
  return match[1];
}

/**
 * The route below the function name: hosted functions see `/<fn>/<route>`;
 * `/functions/v1/<fn>/<route>` and a bare `/<route>` are accepted too. Null when
 * the path can't be decoded.
 */
export function routePath(pathname: string, fn: string): string | null {
  const prefix = new RegExp(`^(?:/functions/v1)?/${fn}(?=/|$)`).exec(pathname);
  const rest = prefix ? pathname.slice(prefix[0].length) : pathname;
  try {
    const path = decodeURIComponent(rest === "" ? "/" : rest);
    return path.length > 1 && path.endsWith("/") ? path.slice(0, -1) : path;
  } catch {
    return null;
  }
}

export class BodyTooLarge extends Error {
  constructor() {
    super("body too large");
    this.name = "BodyTooLarge";
  }
}

/** The request body as text, rejecting with BodyTooLarge past [limit] bytes. */
export async function readTextLimited(req: Request, limit: number): Promise<string> {
  const declared = req.headers.get("content-length");
  if (declared !== null && Number(declared) > limit) {
    await req.body?.cancel().catch(() => {});
    throw new BodyTooLarge();
  }
  if (!req.body) return "";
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
  return new TextDecoder("utf-8", { fatal: true }).decode(out);
}

/** Thrown when an upstream did not answer in time. */
export class UpstreamTimeout extends Error {
  constructor() {
    super("upstream timeout");
    this.name = "UpstreamTimeout";
  }
}

/** fetch with a deadline (the whole exchange is small JSON, so the body is read inside it). */
export async function fetchWithTimeout(
  fetchFn: FetchFn,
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
    return await Promise.race([fetchFn(url, { ...init, signal: controller.signal }), timedOut]);
  } catch (e) {
    if (controller.signal.reason instanceof UpstreamTimeout) throw controller.signal.reason;
    throw e;
  } finally {
    clearTimeout(timer);
  }
}

const encoder = new TextEncoder();

export async function sha256Hex(text: string): Promise<string> {
  const digest = new Uint8Array(await crypto.subtle.digest("SHA-256", encoder.encode(text)));
  return Array.from(digest, (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Constant-time string comparison (compares SHA-256 digests, so lengths don't leak). */
export async function timingSafeEqual(a: string, b: string): Promise<boolean> {
  const [x, y] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(a)),
    crypto.subtle.digest("SHA-256", encoder.encode(b)),
  ]);
  const u = new Uint8Array(x);
  const v = new Uint8Array(y);
  let diff = 0;
  for (let i = 0; i < u.length; i++) diff |= u[i] ^ v[i];
  return diff === 0;
}

export function base64UrlEncode(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

/** Decodes standard or URL-safe base64, with or without padding. Throws on bad input. */
export function base64Decode(text: string): Uint8Array<ArrayBuffer> {
  const clean = text.replace(/\s+/g, "").replaceAll("-", "+").replaceAll("_", "/");
  const padded = clean + "=".repeat((4 - (clean.length % 4)) % 4);
  const bin = atob(padded);
  return Uint8Array.from(bin, (c) => c.charCodeAt(0));
}

/** A short, non-reversible reference to a purchase token for logs. */
export async function tokenRef(token: string): Promise<string> {
  return (await sha256Hex(token)).slice(0, 12);
}
