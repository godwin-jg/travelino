import {
  badRequest,
  BodyTooLarge,
  errorResponse,
  fetchWithTimeout,
  NO_STORE,
  notConfigured,
  notFound,
  readBodyLimited,
  upstreamError,
} from "../http.ts";
import {
  charge,
  chargePlanSession,
  refund,
  refundAfterFetchError,
  refundPlanSession,
  refundPlanSessionAfterFetchError,
} from "../quota.ts";
import type { PlanCharge } from "../quota.ts";
import type { Bucket, Ctx, Env } from "../types.ts";

export const GEMINI_BASE = "https://generativelanguage.googleapis.com/v1beta/models";

export const MAX_BODY_BYTES = 256 * 1024;
export const DEFAULT_MAX_OUTPUT_TOKENS = 32_768;

/**
 * A response must START within the platform's 150 s request idle timeout. Give up a
 * little earlier so the client gets a clean 502 instead of a cut connection. The unit
 * stays charged: Google has accepted the request and bills what it generates. Only the
 * wait for response headers is timed: a started SSE stream is not.
 */
const GEMINI_HEADERS_TIMEOUT_MS = 140_000;

interface LogicalModel {
  secret: string;
  fallback: string;
  bucket: Bucket;
}

/** Logical model names the app uses -> the secret holding the real model id. */
export const LOGICAL_MODELS: ReadonlyMap<string, LogicalModel> = new Map([
  ["plan", { secret: "AI_MODEL_PLAN", fallback: "gemini-2.5-flash-lite", bucket: "gemini_heavy" }],
  ["plan_backup", {
    secret: "AI_MODEL_PLAN_BACKUP",
    fallback: "gemini-2.5-flash",
    bucket: "gemini_heavy",
  }],
  ["expert", { secret: "AI_MODEL_EXPERT", fallback: "gemini-2.5-pro", bucket: "gemini_heavy" }],
  ["workhorse", {
    secret: "AI_MODEL_WORKHORSE",
    fallback: "gemini-2.5-flash",
    bucket: "gemini_light",
  }],
  ["budget", {
    secret: "AI_MODEL_BUDGET",
    fallback: "gemini-2.5-flash-lite",
    bucket: "gemini_light",
  }],
]);

const GEMINI_PATH =
  /^\/gemini\/v1beta\/models\/([A-Za-z0-9_]+):(generateContent|streamGenerateContent)$/;

const MODEL_ID = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;

/** The real model id for [logical], or null when its secret holds something unusable. */
export function resolveModel(env: Env, logical: LogicalModel): string | null {
  let id = (env.get(logical.secret) ?? "").trim();
  if (id === "") return logical.fallback;
  if (id.startsWith("models/")) id = id.slice("models/".length);
  return MODEL_ID.test(id) ? id : null;
}

export function maxOutputTokens(env: Env): number {
  const raw = (env.get("AI_MAX_OUTPUT_TOKENS") ?? "").trim();
  const n = Number(raw);
  return raw !== "" && Number.isInteger(n) && n > 0 ? n : DEFAULT_MAX_OUTPUT_TOKENS;
}

type Json = Record<string, unknown>;

const isObject = (v: unknown): v is Json =>
  typeof v === "object" && v !== null && !Array.isArray(v);

/** A JSON key without case or underscores: `inline_data`, `inlineData` -> `inlinedata`. */
const normalizeKey = (k: string) => k.replaceAll("_", "").toLowerCase();

/**
 * Part fields that carry media: inline bytes (images, PDF, audio, video) or file URIs.
 * Google bills media by page, duration or resolution, not by size (a few KB of PDF can
 * be 1000 pages x 258 tokens), so the body cap would no longer bound input tokens.
 * The app sends text only.
 */
const MEDIA_KEYS = new Set(["inlinedata", "filedata"]);

/** Request fields that hold parts: `contents` and the system instruction. */
const PART_FIELDS = new Set(["contents", "systeminstruction"]);

const MAX_SCAN_DEPTH = 32;

/**
 * "media" when [value] holds an inline-media or file part anywhere, "deep" when it
 * nests deeper than can be checked (refused too: fail closed), else null.
 */
function findMedia(value: unknown, depth = 0): "media" | "deep" | null {
  if (depth > MAX_SCAN_DEPTH) return "deep";
  if (Array.isArray(value)) {
    for (const v of value) {
      const found = findMedia(v, depth + 1);
      if (found) return found;
    }
    return null;
  }
  if (!isObject(value)) return null;
  for (const [k, v] of Object.entries(value)) {
    if (MEDIA_KEYS.has(normalizeKey(k))) return "media";
    const found = findMedia(v, depth + 1);
    if (found) return found;
  }
  return null;
}

const FUNCTION_TOOL_KEYS = new Set(["functionDeclarations", "function_declarations"]);

/**
 * Validates and caps a generateContent request body in place. Refuses what the app
 * never sends and that would bill beyond text tokens (grounding / code / URL tools,
 * inline media and file parts, cached content); clamps maxOutputTokens and
 * candidateCount.
 */
export function sanitizeGeminiBody(
  body: unknown,
  realModel: string,
  maxTokens: number,
): Json | Response {
  if (!isObject(body)) return badRequest("Request body must be a JSON object.");
  for (const key of ["generation_config", "cachedContent", "cached_content"]) {
    if (key in body) return badRequest(`${key} is not supported.`);
  }
  if (!Array.isArray(body.contents) || body.contents.length === 0) {
    return badRequest("contents is required.");
  }
  for (const [key, value] of Object.entries(body)) {
    if (!PART_FIELDS.has(normalizeKey(key))) continue;
    const found = findMedia(value);
    if (found === "media") return badRequest("Media and file parts are not supported.");
    if (found === "deep") return badRequest("Request body is nested too deeply.");
  }
  if ("tools" in body) {
    const tools = body.tools;
    if (
      !Array.isArray(tools) ||
      !tools.every((t) => isObject(t) && Object.keys(t).every((k) => FUNCTION_TOOL_KEYS.has(k)))
    ) {
      return badRequest("Only function-calling tools are supported.");
    }
  }

  const config = body.generationConfig ?? {};
  if (!isObject(config)) return badRequest("generationConfig must be an object.");
  if ("max_output_tokens" in config || "candidate_count" in config) {
    return badRequest("Use camelCase generationConfig fields.");
  }
  const requested = config.maxOutputTokens;
  config.maxOutputTokens = typeof requested === "number" && Number.isFinite(requested) &&
      requested >= 1
    ? Math.min(Math.floor(requested), maxTokens)
    : maxTokens;
  if ("candidateCount" in config) config.candidateCount = 1;
  body.generationConfig = config;

  // The SDK echoes the (logical) model name in the body; make it the real one.
  if ("model" in body) body.model = `models/${realModel}`;
  return body;
}

/** Google's error body, minus any echo of the key. */
async function passThroughError(res: Response, key: string): Promise<Response> {
  const text = await res.text();
  return new Response(text.includes(key) ? text.replaceAll(key, "[redacted]") : text, {
    status: res.status,
    headers: {
      "content-type": res.headers.get("content-type") ?? "application/json; charset=utf-8",
      "cache-control": NO_STORE,
    },
  });
}

/** Handles /gemini/* routes; null when [path] is not one. */
export async function handleGemini(ctx: Ctx, path: string): Promise<Response | null> {
  const match = GEMINI_PATH.exec(path);
  if (!match) return null;
  const [, name, method] = match;
  ctx.route = `gemini:${method}`;
  if (ctx.req.method !== "POST") return notFound();
  const logical = LOGICAL_MODELS.get(name);
  if (!logical) return notFound("Unknown model.");
  ctx.route = `gemini/${name}:${method}`;
  ctx.bucket = logical.bucket;

  const apiKey = ctx.deps.env.get("GEMINI_API_KEY")?.trim();
  const realModel = resolveModel(ctx.deps.env, logical);
  if (!apiKey || !realModel) return notConfigured();

  let raw: Uint8Array;
  try {
    raw = await readBodyLimited(ctx.req, MAX_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLarge) {
      return errorResponse(413, "too_large", "This request is too large.");
    }
    return badRequest("Couldn't read the request body.");
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(raw));
  } catch {
    return badRequest("Request body must be JSON.");
  }
  const body = sanitizeGeminiBody(parsed, realModel, maxOutputTokens(ctx.deps.env));
  if (body instanceof Response) return body;

  // Heavy (plan) requests first spend the user's AI plan session (bucket
  // ai_plans: one unit per session, see migration 036); gemini_heavy still
  // counts every request as the backstop.
  let plan: PlanCharge | null = null;
  if (logical.bucket === "gemini_heavy") {
    const planned = await chargePlanSession(ctx);
    if (planned instanceof Response) return planned;
    plan = planned;
  }

  const denied = await charge(ctx, logical.bucket, 1);
  if (denied) {
    await refundPlanSession(ctx, plan);
    return denied;
  }

  const stream = method === "streamGenerateContent";
  const upstream = `${GEMINI_BASE}/${encodeURIComponent(realModel)}:${method}${
    stream ? "?alt=sse" : ""
  }`;
  let res: Response;
  try {
    res = await fetchWithTimeout(ctx.deps, upstream, {
      method: "POST",
      headers: { "content-type": "application/json", "x-goog-api-key": apiKey },
      body: JSON.stringify(body),
    }, GEMINI_HEADERS_TIMEOUT_MS);
  } catch (e) {
    // A timeout stays charged; see GEMINI_HEADERS_TIMEOUT_MS.
    await refundAfterFetchError(ctx, logical.bucket, 1, e);
    await refundPlanSessionAfterFetchError(ctx, plan, e);
    return upstreamError();
  }

  if (res.status !== 200) {
    if (res.status >= 500) {
      await refund(ctx, logical.bucket, 1);
      await refundPlanSession(ctx, plan);
    }
    try {
      return await passThroughError(res, apiKey);
    } catch {
      return upstreamError();
    }
  }

  // Success: hand Google's body straight through, never buffered, so SSE chunks
  // reach the app as Google sends them.
  return new Response(res.body, {
    status: 200,
    headers: stream
      ? {
        "content-type": "text/event-stream",
        "cache-control": NO_STORE,
        "x-accel-buffering": "no",
      }
      : {
        "content-type": res.headers.get("content-type") ?? "application/json; charset=utf-8",
        "cache-control": NO_STORE,
      },
  });
}
