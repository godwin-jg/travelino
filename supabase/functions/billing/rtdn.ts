/**
 * Edge Function "billing-rtdn" (JWT verification OFF): the Pub/Sub push endpoint
 * for Google Play Real-time developer notifications.
 *
 *   POST /billing-rtdn?token=<PLAY_RTDN_TOKEN>   Pub/Sub push body (wrapped or unwrapped)
 *
 * A notification only says that a purchase changed; the purchase is always read
 * again from the Play Developer API, which is the source of truth, and the ledger
 * updated from that read. Answers 200 (Pub/Sub acknowledges) for anything that
 * can never succeed (unknown tokens, other apps, malformed bodies), and 503 when
 * a retry can help (Google or the database unreachable, a missed acknowledge), so
 * Pub/Sub redelivers. Logs carry notification types, outcomes and states only.
 */
import { recordAndFulfil } from "./fulfil.ts";
import {
  base64Decode,
  BodyTooLarge,
  errorName,
  errorResponse,
  jsonResponse,
  notConfigured,
  notFound,
  readTextLimited,
  routePath,
  timingSafeEqual,
  tokenRef,
} from "./http.ts";
import { PlayClient, PlayError } from "./play.ts";
import type { PlayApi } from "./play.ts";
import { accountHash, fromProduct, fromSubscription, readPlayConfig } from "./purchase.ts";
import type { PlayConfig } from "./purchase.ts";
import type { BillingDeps, LogEntry } from "./types.ts";

const MAX_BODY_BYTES = 64 * 1024;
const PURCHASE_TOKEN = /^[A-Za-z0-9._:-]{1,2048}$/;

/** SubscriptionNotification.notificationType values used here (RTDN reference). */
export const SUBSCRIPTION_PURCHASED = 4;
/** VoidedPurchaseNotification.productType: a one-time purchase. */
export const PRODUCT_TYPE_ONE_TIME = 2;
/** VoidedPurchaseNotification.refundType: quantity-based partial refund. */
export const REFUND_QUANTITY_BASED_PARTIAL = 2;

type Json = Record<string, unknown>;
const rec = (v: unknown): Json =>
  typeof v === "object" && v !== null && !Array.isArray(v) ? v as Json : {};

interface Ctx {
  req: Request;
  url: URL;
  deps: BillingDeps;
  log: Partial<LogEntry>;
}

/** 200 (Pub/Sub: acknowledged) with what happened. */
const done = (ctx: Ctx, outcome: string, state?: string) => {
  ctx.log.outcome = outcome;
  if (state) ctx.log.state = state;
  return jsonResponse(200, { ok: true, outcome });
};

/** 503 (Pub/Sub: redeliver later). */
const retryLater = (ctx: Ctx, outcome: string) => {
  ctx.log.outcome = outcome;
  return errorResponse(503, "upstream_error", "Try again later.");
};

function defaultLog(entry: LogEntry): void {
  console.log(JSON.stringify(entry));
}

export async function handleRtdn(req: Request, deps: BillingDeps): Promise<Response> {
  const started = performance.now();
  const ctx: Ctx = { req, url: new URL(req.url), deps, log: {} };
  let res: Response;
  try {
    res = await dispatch(ctx);
  } catch (e) {
    console.error(`[billing-rtdn] failed: ${errorName(e)}`);
    res = retryLater(ctx, e instanceof PlayError ? `play_${e.kind}` : "error");
  }
  (deps.log ?? defaultLog)({
    fn: "billing-rtdn",
    route: "rtdn",
    status: res.status,
    ms: Math.round(performance.now() - started),
    ...ctx.log,
  });
  return res;
}

/** The DeveloperNotification in a push body: Pub/Sub's wrapper, or unwrapped. */
export function parseNotification(text: string): Json | null {
  let body: unknown;
  try {
    body = JSON.parse(text);
  } catch {
    return null;
  }
  const message = rec(rec(body).message);
  if (typeof message.data === "string") {
    try {
      const decoded = new TextDecoder("utf-8", { fatal: true }).decode(base64Decode(message.data));
      const notification = JSON.parse(decoded);
      return typeof notification === "object" && notification !== null &&
          !Array.isArray(notification)
        ? notification
        : null;
    } catch {
      return null;
    }
  }
  return typeof rec(body).packageName === "string" ? rec(body) : null;
}

async function dispatch(ctx: Ctx): Promise<Response> {
  const path = routePath(ctx.url.pathname, "billing-rtdn");
  if (path !== "/" || ctx.req.method !== "POST") return notFound();

  const expected = (ctx.deps.env.get("PLAY_RTDN_TOKEN") ?? "").trim();
  if (expected === "") {
    console.error("[billing-rtdn] PLAY_RTDN_TOKEN is not set");
    ctx.log.outcome = "not_configured";
    return notConfigured();
  }
  const given = ctx.url.searchParams.get("token") ?? "";
  if (!(await timingSafeEqual(given, expected))) {
    ctx.log.outcome = "bad_token";
    return errorResponse(401, "unauthenticated", "Unauthorized.");
  }

  let text: string;
  try {
    text = await readTextLimited(ctx.req, MAX_BODY_BYTES);
  } catch (e) {
    return done(ctx, e instanceof BodyTooLarge ? "too_large" : "unreadable");
  }
  const notification = parseNotification(text);
  if (!notification) return done(ctx, "malformed");

  const cfg = readPlayConfig(ctx.deps.env);
  if ("missing" in cfg) {
    console.error(`[billing-rtdn] not configured: ${cfg.missing.join(", ")}`);
    ctx.log.outcome = "not_configured";
    return notConfigured();
  }
  if (notification.packageName !== cfg.packageName) return done(ctx, "other_package");

  const play = new PlayClient(cfg.packageName, cfg.serviceAccount, ctx.deps);
  if (notification.testNotification !== undefined) {
    ctx.log.type = "test";
    return done(ctx, "test");
  }
  if (notification.subscriptionNotification !== undefined) {
    return await subscriptionChanged(ctx, cfg, play, rec(notification.subscriptionNotification));
  }
  if (notification.oneTimeProductNotification !== undefined) {
    return await oneTimeChanged(ctx, cfg, play, rec(notification.oneTimeProductNotification));
  }
  if (notification.voidedPurchaseNotification !== undefined) {
    return await voided(ctx, cfg, play, rec(notification.voidedPurchaseNotification));
  }
  if (notification.pendingRefundReviewNotification !== undefined) {
    // A chargeback for the owner to review in Play Console; nothing changes yet.
    ctx.log.type = "refund_review";
    return done(ctx, "refund_review");
  }
  return done(ctx, "ignored");
}

async function purchaseToken(ctx: Ctx, n: Json): Promise<string | null> {
  const token = n.purchaseToken;
  if (typeof token !== "string" || !PURCHASE_TOKEN.test(token)) return null;
  ctx.log.ref = await tokenRef(token);
  return token;
}

/** Google refused the read for good (token expired long ago, other app): nothing to do. */
function gone(ctx: Ctx, e: unknown): Response {
  if (e instanceof PlayError && e.kind === "invalid") return done(ctx, "gone");
  throw e;
}

/** A failed acknowledge / consume that a redelivery can fix: ask Pub/Sub to retry. */
function needsRetry(e: PlayError | null): boolean {
  return e !== null && e.kind !== "invalid";
}

async function subscriptionChanged(
  ctx: Ctx,
  cfg: PlayConfig,
  play: PlayApi,
  n: Json,
): Promise<Response> {
  const type = Number(n.notificationType);
  ctx.log.type = `subscription:${Number.isFinite(type) ? type : "?"}`;
  const token = await purchaseToken(ctx, n);
  if (!token) return done(ctx, "malformed");
  const { store } = ctx.deps;
  const stored = await store.getPurchase(token);
  if (stored && stored.kind !== "subscription") return done(ctx, "kind_mismatch");
  // An unknown token is a purchase the app hasn't verified yet. Only a new
  // purchase can be attributed here, through the subscription it replaced.
  if (!stored && type !== SUBSCRIPTION_PURCHASED) return done(ctx, "unknown_token");

  let data: Json;
  try {
    data = await play.getSubscription(token);
  } catch (e) {
    return gone(ctx, e);
  }
  const record = fromSubscription(token, data, cfg.products);
  if (typeof record === "string") return done(ctx, record);

  let userId = stored?.userId ?? null;
  if (!userId) {
    // Upgrade / plan change / re-signup (linkedPurchaseToken), or a resubscribe
    // from the Play Store (outOfAppPurchaseContext.expiredPurchaseToken): the
    // owner of the earlier token, unless the app tagged it for someone else.
    for (const earlier of [record.linkedPurchaseToken, record.expiredPurchaseToken]) {
      if (!earlier || !PURCHASE_TOKEN.test(earlier)) continue;
      const owner = (await store.getPurchase(earlier))?.userId;
      if (owner) {
        userId = owner;
        break;
      }
    }
    if (!userId) return done(ctx, "unattributed");
    if (
      record.obfuscatedAccountId !== null &&
      record.obfuscatedAccountId !== await accountHash(userId)
    ) {
      return done(ctx, "unattributed");
    }
  }

  const f = await recordAndFulfil(play, store, userId, record, ctx.deps.now());
  if (f.upsert.outcome !== "recorded" && f.upsert.outcome !== "stale") {
    return done(ctx, f.upsert.outcome);
  }
  if (needsRetry(f.ackFailed)) {
    console.error(`[billing-rtdn] acknowledge failed: ${f.ackFailed!.message}`);
    return retryLater(ctx, "ack_failed");
  }
  return done(ctx, stored ? "updated" : "attributed", f.upsert.state ?? undefined);
}

async function oneTimeChanged(
  ctx: Ctx,
  cfg: PlayConfig,
  play: PlayApi,
  n: Json,
): Promise<Response> {
  const type = Number(n.notificationType);
  ctx.log.type = `one_time:${Number.isFinite(type) ? type : "?"}`;
  const token = await purchaseToken(ctx, n);
  if (!token) return done(ctx, "malformed");
  const stored = await ctx.deps.store.getPurchase(token);
  // Nobody to credit until the app verifies it (it does, on its next start).
  if (!stored) return done(ctx, "unknown_token");
  if (stored.kind !== "one_time") return done(ctx, "kind_mismatch");

  let data: Json;
  try {
    data = await play.getProduct(token);
  } catch (e) {
    return gone(ctx, e);
  }
  const record = fromProduct(token, data, cfg.products);
  if (typeof record === "string") return done(ctx, record);
  const f = await recordAndFulfil(play, ctx.deps.store, stored.userId, record, ctx.deps.now());
  if (f.upsert.outcome !== "recorded" && f.upsert.outcome !== "stale") {
    return done(ctx, f.upsert.outcome);
  }
  if (needsRetry(f.consumeFailed)) {
    console.error(`[billing-rtdn] consume failed: ${f.consumeFailed!.message}`);
    return retryLater(ctx, "consume_failed");
  }
  return done(ctx, f.upsert.newlyGranted ? "granted" : "updated", f.upsert.state ?? undefined);
}

/**
 * A refund, chargeback or revocation.
 *   Trip Pass      stops counting at once (or, for a quantity-based partial
 *                  refund, keeps the units Google still counts). A token no
 *                  account has verified yet is remembered so it never grants.
 *   subscription   follows Google's state, which is re-read: a revoked
 *                  subscription reads as expired and becomes refunded (Pro
 *                  ends now); one Google still keeps (a refund of an earlier
 *                  order, a refund the owner issued without revoking access,
 *                  or one in account hold or paused) is recorded as Google says
 *                  and can recover.
 */
async function voided(ctx: Ctx, cfg: PlayConfig, play: PlayApi, n: Json): Promise<Response> {
  const productType = Number(n.productType);
  ctx.log.type = `voided:${productType || "?"}:${Number(n.refundType) || "?"}`;
  const token = await purchaseToken(ctx, n);
  if (!token) return done(ctx, "malformed");
  const { store } = ctx.deps;
  const stored = await store.getPurchase(token);
  if (!stored) {
    if (
      productType === PRODUCT_TYPE_ONE_TIME &&
      Number(n.refundType) !== REFUND_QUANTITY_BASED_PARTIAL
    ) {
      return done(ctx, await store.noteVoided(token) === "noted" ? "voided_unknown" : "refunded");
    }
    return done(ctx, "unknown_token");
  }
  const now = ctx.deps.now();

  if (stored.kind === "subscription") {
    let record = null;
    try {
      const read = fromSubscription(token, await play.getSubscription(token), cfg.products);
      record = typeof read === "string" ? null : read;
    } catch (e) {
      if (!(e instanceof PlayError) || e.kind !== "invalid") throw e;
    }
    if (record && record.state !== "expired") {
      await recordAndFulfil(play, store, stored.userId, record, now);
      return done(ctx, "voided_not_revoked", record.state);
    }
    if (record) await store.upsertPurchase(stored.userId, record, now);
    await store.markRefunded(token);
    return done(ctx, "refunded", "refunded");
  }

  let remaining: number | null = null;
  if (Number(n.refundType) === REFUND_QUANTITY_BASED_PARTIAL) {
    try {
      const read = fromProduct(token, await play.getProduct(token), cfg.products);
      remaining = typeof read === "string" ? null : read.refundableQuantity;
    } catch (e) {
      if (!(e instanceof PlayError) || e.kind !== "invalid") throw e;
    }
  }
  const outcome = await store.markRefunded(token, remaining);
  return done(ctx, outcome, outcome === "refunded" ? "refunded" : undefined);
}
