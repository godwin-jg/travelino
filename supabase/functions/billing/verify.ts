/**
 * Edge Function "billing" (JWT verification on). See docs/monetization.md.
 *
 *   POST /verify  {"product_id", "purchase_token", "kind": "subscription"|"one_time"}
 *     Checks the purchase with the Google Play Developer API, records it for the
 *     signed-in user, acknowledges / consumes it, and answers with the user's
 *     entitlements (my_entitlements() shape) plus `purchase`. Safe to retry.
 *   GET /health   {"ok":true,"user":"<uid>","play":{...configuration status}}
 *
 * Pure: everything outside the request comes in through [BillingDeps].
 */
import { recordAndFulfil } from "./fulfil.ts";
import { accessToken } from "./google_auth.ts";
import {
  badRequest,
  bearerToken,
  BodyTooLarge,
  busy,
  errorName,
  errorResponse,
  jsonResponse,
  notConfigured,
  notFound,
  readTextLimited,
  routePath,
  tokenRef,
  upstreamError,
} from "./http.ts";
import { PlayClient, PlayError } from "./play.ts";
import { accountHash, fromProduct, fromSubscription, kindOf, readPlayConfig } from "./purchase.ts";
import type { PlayConfig } from "./purchase.ts";
import type { BillingDeps, Kind, LogEntry, PurchaseState, StoredPurchase } from "./types.ts";

const MAX_BODY_BYTES = 16 * 1024;
const PURCHASE_TOKEN = /^[A-Za-z0-9._:-]{1,2048}$/;
const PRODUCT_ID = /^[a-z0-9][a-z0-9._]{0,148}$/;

/**
 * A recorded purchase this recent (and settled) is answered from the ledger
 * without asking Google again; notifications keep it current in between.
 */
export const FRESH_MS = 10 * 60_000;

interface Ctx {
  req: Request;
  url: URL;
  deps: BillingDeps;
  route: string;
  log: Partial<LogEntry>;
}

const unauthenticated = () =>
  errorResponse(401, "unauthenticated", "Your session has expired. Please sign in again.");

const otherAccount = () =>
  errorResponse(
    409,
    "other_account",
    "This purchase belongs to a different Travelino account. Sign in with that account to use it.",
  );

const invalidPurchase = (message: string) => errorResponse(400, "invalid_purchase", message);

function defaultLog(entry: LogEntry): void {
  console.log(JSON.stringify(entry));
}

export async function handleBilling(req: Request, deps: BillingDeps): Promise<Response> {
  const started = performance.now();
  const ctx: Ctx = { req, url: new URL(req.url), deps, route: "auth", log: {} };
  let res: Response;
  try {
    res = await dispatch(ctx);
  } catch (e) {
    console.error(`[billing] unhandled error on ${ctx.route}: ${errorName(e)}`);
    res = errorResponse(502, "upstream_error", "Something went wrong. Please try again.");
  }
  (deps.log ?? defaultLog)({
    fn: "billing",
    route: ctx.route,
    status: res.status,
    ms: Math.round(performance.now() - started),
    ...ctx.log,
  });
  return res;
}

async function dispatch(ctx: Ctx): Promise<Response> {
  const token = bearerToken(ctx.req.headers.get("authorization"));
  if (!token) return unauthenticated();
  let userId: string | null;
  try {
    userId = await ctx.deps.verifyUser(token);
  } catch (e) {
    console.error(`[billing] sign-in check failed: ${errorName(e)}`);
    return errorResponse(
      502,
      "upstream_error",
      "Couldn't verify your sign-in right now. Please try again.",
    );
  }
  if (!userId) return unauthenticated();

  ctx.route = "not_found";
  const path = routePath(ctx.url.pathname, "billing");
  if (path === "/verify" && ctx.req.method === "POST") {
    ctx.route = "verify";
    return await verify(ctx, userId);
  }
  if (path === "/health" && ctx.req.method === "GET") {
    ctx.route = "health";
    return await health(ctx, userId);
  }
  return notFound();
}

async function health(ctx: Ctx, userId: string): Promise<Response> {
  const cfg = readPlayConfig(ctx.deps.env);
  if ("missing" in cfg) {
    return jsonResponse(200, { ok: false, user: userId, play: { missing: cfg.missing } });
  }
  const play: Record<string, unknown> = {
    package_name: cfg.packageName,
    products: Object.fromEntries(cfg.products),
  };
  // ?check=google: also get an OAuth token (no Play API call, no quota). The
  // reason for a failure goes to the function log only.
  if (ctx.url.searchParams.get("check") === "google") {
    try {
      await accessToken(cfg.serviceAccount, ctx.deps.fetch, ctx.deps.tokens, ctx.deps.now);
      play.google_token = "ok";
    } catch (e) {
      console.error(`[billing] health: no Google token: ${errorName(e)}`);
      play.google_token = "error";
    }
  }
  return jsonResponse(200, { ok: true, user: userId, play });
}

interface VerifyRequest {
  productId: string;
  token: string;
  kind: Kind;
}

async function parseRequest(req: Request): Promise<VerifyRequest | Response> {
  let text: string;
  try {
    text = await readTextLimited(req, MAX_BODY_BYTES);
  } catch (e) {
    if (e instanceof BodyTooLarge) {
      return errorResponse(413, "too_large", "This request is too large.");
    }
    return badRequest("Couldn't read the request body.");
  }
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return badRequest("Request body must be JSON.");
  }
  if (typeof body !== "object" || body === null || Array.isArray(body)) {
    return badRequest("Request body must be a JSON object.");
  }
  const { product_id: productId, purchase_token: token, kind } = body as Record<string, unknown>;
  if (typeof productId !== "string" || !PRODUCT_ID.test(productId)) {
    return badRequest("product_id is missing or malformed.");
  }
  if (typeof token !== "string" || !PURCHASE_TOKEN.test(token)) {
    return badRequest("purchase_token is missing or malformed.");
  }
  if (kind !== "subscription" && kind !== "one_time") {
    return badRequest('kind must be "subscription" or "one_time".');
  }
  return { productId, token, kind };
}

/** Nothing left to do with Google for this purchase right now. */
function settled(p: StoredPurchase, now: Date): boolean {
  if (p.state === "pending") return false;
  if (p.kind === "one_time") {
    return (p.granted && p.consumed) || p.state === "refunded" || p.state === "canceled";
  }
  const paid = p.state === "active" || p.state === "grace" || p.state === "canceled";
  if (paid && !p.acknowledged) return false;
  if (p.state === "expired" || p.state === "refunded") return true;
  return now.getTime() - Date.parse(p.checkedAt) < FRESH_MS;
}

interface PurchaseSummary {
  product_id: string;
  kind: Kind;
  state: PurchaseState | null;
  expires_at: string | null;
  acknowledged: boolean;
  consumed: boolean;
}

const isoOrNull = (v: string | null) => {
  const ms = v ? Date.parse(v) : NaN;
  return Number.isFinite(ms) ? new Date(ms).toISOString() : null;
};

/** 200: the user's entitlements (my_entitlements() shape) plus this purchase. */
async function answer(ctx: Ctx, userId: string, purchase: PurchaseSummary): Promise<Response> {
  let entitlements;
  try {
    entitlements = await ctx.deps.store.entitlements(userId);
  } catch (e) {
    console.error(`[billing] entitlements read failed: ${errorName(e)}`);
    return busy();
  }
  return jsonResponse(200, {
    ...entitlements,
    expires_at: isoOrNull(entitlements.expires_at),
    purchase: { ...purchase, expires_at: isoOrNull(purchase.expires_at) },
  });
}

function playFailure(ctx: Ctx, e: unknown): Response {
  if (!(e instanceof PlayError)) throw e;
  ctx.log.outcome = `play_${e.kind}`;
  if (e.kind === "invalid") {
    return invalidPurchase("Google Play doesn't recognise this purchase.");
  }
  console.error(`[billing] ${e.message}`);
  return e.kind === "permission" ? notConfigured() : upstreamError();
}

async function verify(ctx: Ctx, userId: string): Promise<Response> {
  const { deps } = ctx;
  const cfg: PlayConfig | { missing: string[] } = readPlayConfig(deps.env);
  if ("missing" in cfg) {
    console.error(`[billing] not configured: ${cfg.missing.join(", ")}`);
    return notConfigured();
  }
  const parsed = await parseRequest(ctx.req);
  if (parsed instanceof Response) return parsed;
  const { productId, token, kind } = parsed;
  ctx.log.product = productId;
  ctx.log.kind = kind;
  ctx.log.ref = await tokenRef(token);

  const role = cfg.products.get(productId);
  if (!role) return badRequest("Unknown product.");
  if (kindOf(role) !== kind) return badRequest("kind doesn't match the product.");

  let stored: StoredPurchase | null;
  try {
    stored = await deps.store.getPurchase(token);
  } catch (e) {
    console.error(`[billing] ledger read failed: ${errorName(e)}`);
    return busy();
  }
  // A token belongs to the first account that verified it: no replays to another one.
  if (stored && stored.userId !== userId) {
    ctx.log.outcome = "other_account";
    return otherAccount();
  }
  if (stored && (stored.productId !== productId || stored.kind !== kind)) {
    return invalidPurchase("This purchase is for a different product.");
  }
  const now = deps.now();
  if (stored && settled(stored, now)) {
    ctx.log.outcome = "cached";
    ctx.log.state = stored.state;
    return await answer(ctx, userId, {
      product_id: stored.productId,
      kind: stored.kind,
      state: stored.state,
      expires_at: stored.expiresAt,
      acknowledged: stored.acknowledged,
      consumed: stored.consumed,
    });
  }

  // Every Play API read is charged to the user (bucket billing_verify), so a
  // looping or hostile client can't exhaust the app's Play API quota.
  let quota;
  try {
    quota = await deps.store.chargeVerify(userId);
  } catch (e) {
    console.error(`[billing] quota check failed: ${errorName(e)}`);
    return busy();
  }
  if (quota?.allowed !== true) {
    ctx.log.outcome = "quota";
    const scope = quota?.scope === "user" ? "user" : "global";
    return errorResponse(
      429,
      "quota_exceeded",
      scope === "user"
        ? "Too many purchase checks today. Please try again tomorrow."
        : "Travelino is busy right now. Please try again later.",
      { bucket: "billing_verify", scope, resets_at: quota?.resets_at ?? null },
    );
  }

  const play = new PlayClient(cfg.packageName, cfg.serviceAccount, deps);
  let data: Record<string, unknown>;
  try {
    data = kind === "subscription"
      ? await play.getSubscription(token)
      : await play.getProduct(token);
  } catch (e) {
    return playFailure(ctx, e);
  }
  const record = kind === "subscription"
    ? fromSubscription(token, data, cfg.products)
    : fromProduct(token, data, cfg.products);
  if (record === "not_ours") {
    ctx.log.outcome = "not_ours";
    return invalidPurchase("This purchase isn't for a Travelino product.");
  }
  if (record === "malformed") {
    ctx.log.outcome = "malformed";
    return upstreamError();
  }
  if (record.productId !== productId) {
    return invalidPurchase("This purchase is for a different product.");
  }
  // The app tags each purchase with a hash of the buyer's user id; a purchase
  // tagged for another account is not this user's (no matter who sends it).
  if (
    record.obfuscatedAccountId !== null && record.obfuscatedAccountId !== await accountHash(userId)
  ) {
    ctx.log.outcome = "account_mismatch";
    return otherAccount();
  }

  let fulfilment;
  try {
    fulfilment = await recordAndFulfil(play, deps.store, userId, record, now);
  } catch (e) {
    console.error(`[billing] recording failed: ${errorName(e)}`);
    return busy();
  }
  const { upsert } = fulfilment;
  ctx.log.state = upsert.state ?? undefined;
  switch (upsert.outcome) {
    case "other_account":
      ctx.log.outcome = "other_account";
      return otherAccount();
    case "no_account":
      ctx.log.outcome = "no_account";
      return unauthenticated();
    case "mismatch":
      return invalidPurchase("This purchase is for a different product.");
  }
  if (fulfilment.ackFailed) {
    console.error(`[billing] acknowledge failed: ${fulfilment.ackFailed.message}`);
  }
  if (fulfilment.consumeFailed) {
    console.error(`[billing] consume failed: ${fulfilment.consumeFailed.message}`);
  }
  ctx.log.outcome = upsert.newlyGranted ? "granted" : upsert.outcome;
  return await answer(ctx, userId, {
    product_id: record.productId,
    kind,
    state: upsert.state,
    expires_at: upsert.expiresAt,
    acknowledged: upsert.acknowledged,
    consumed: upsert.consumed,
  });
}
