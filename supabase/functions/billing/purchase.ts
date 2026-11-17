/** Configuration and the mapping from Google's purchase resources to ledger records. */
import { parseServiceAccount } from "./google_auth.ts";
import type { ServiceAccount } from "./google_auth.ts";
import { sha256Hex } from "./http.ts";
import type { Env, Kind, ProductRole, PurchaseRecord, PurchaseState } from "./types.ts";

/** PLAY_PRODUCT_IDS when unset: the products docs/monetization.md asks the owner to create. */
export const DEFAULT_PRODUCTS = "travelino_pro:subscription,trip_pass:trip_pass";

/** Play product ids: lowercase letters, digits, '_' and '.', starting with a letter or digit. */
const PRODUCT_ID = /^[a-z0-9][a-z0-9._]{0,148}$/;
const PACKAGE_NAME = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/;

/**
 * PLAY_PRODUCT_IDS: comma-separated `<product id>:<role>`, role `subscription`
 * (Pro while active) or `trip_pass` (consumable, trip_pass_days of Pro). Null
 * when malformed.
 */
export function parseProducts(raw: string | undefined): Map<string, ProductRole> | null {
  const text = (raw ?? "").trim() || DEFAULT_PRODUCTS;
  const products = new Map<string, ProductRole>();
  for (const entry of text.split(/[\s,]+/).filter((s) => s !== "")) {
    const match = /^([^:]+):(subscription|trip_pass)$/.exec(entry);
    if (!match || !PRODUCT_ID.test(match[1])) return null;
    products.set(match[1], match[2] as ProductRole);
  }
  return products.size > 0 ? products : null;
}

export const kindOf = (role: ProductRole): Kind =>
  role === "subscription" ? "subscription" : "one_time";

export interface PlayConfig {
  packageName: string;
  products: Map<string, ProductRole>;
  serviceAccount: ServiceAccount;
}

/** Read on every request, so a changed secret applies without a redeploy. */
export function readPlayConfig(env: Env): PlayConfig | { missing: string[] } {
  const missing: string[] = [];
  const packageName = (env.get("ANDROID_PACKAGE_NAME") ?? "").trim();
  if (!PACKAGE_NAME.test(packageName)) missing.push("ANDROID_PACKAGE_NAME");
  const products = parseProducts(env.get("PLAY_PRODUCT_IDS"));
  if (!products) missing.push("PLAY_PRODUCT_IDS");
  const serviceAccount = parseServiceAccount(env.get("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON"));
  if (!serviceAccount) missing.push("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON");
  if (missing.length > 0 || !products || !serviceAccount) return { missing };
  return { packageName, products, serviceAccount };
}

/**
 * What the app passes as obfuscatedAccountId (in_app_purchase's
 * applicationUserName): lowercase hex SHA-256 of the Supabase user id, as text.
 */
export function accountHash(userId: string): Promise<string> {
  return sha256Hex(userId.toLowerCase());
}

type Json = Record<string, unknown>;
const rec = (v: unknown): Json =>
  typeof v === "object" && v !== null && !Array.isArray(v) ? v as Json : {};
const str = (v: unknown): string | null => typeof v === "string" && v !== "" ? v : null;
const list = (v: unknown): Json[] => Array.isArray(v) ? v.map(rec) : [];

/** An RFC 3339 timestamp as ISO, or null. */
function iso(v: unknown): string | null {
  if (typeof v !== "string") return null;
  const ms = Date.parse(v);
  return Number.isNaN(ms) ? null : new Date(ms).toISOString();
}

function count(v: unknown): number | null {
  const n = typeof v === "string" ? Number(v) : v;
  return typeof n === "number" && Number.isInteger(n) && n >= 0 && n <= 1000 ? n : null;
}

/** subscriptionsv2 SubscriptionState -> play_purchases.state. Unknown states grant nothing. */
const SUBSCRIPTION_STATES: Record<string, PurchaseState> = {
  SUBSCRIPTION_STATE_ACTIVE: "active",
  SUBSCRIPTION_STATE_IN_GRACE_PERIOD: "grace",
  SUBSCRIPTION_STATE_ON_HOLD: "on_hold",
  SUBSCRIPTION_STATE_PAUSED: "paused",
  SUBSCRIPTION_STATE_CANCELED: "canceled",
  SUBSCRIPTION_STATE_EXPIRED: "expired",
  SUBSCRIPTION_STATE_PENDING: "pending",
  SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED: "expired",
};

/** productsv2 PurchaseState -> play_purchases.state. */
const PRODUCT_STATES: Record<string, PurchaseState> = {
  PURCHASED: "active",
  PENDING: "pending",
  CANCELLED: "canceled",
  CANCELED: "canceled",
};

/** The purchase isn't one of our products / Google's answer can't be used. */
export type NotARecord = "not_ours" | "malformed";

/** A SubscriptionPurchaseV2 for [token] as a ledger record. */
export function fromSubscription(
  token: string,
  data: unknown,
  products: Map<string, ProductRole>,
): PurchaseRecord | NotARecord {
  const o = rec(data);
  const ours = list(o.lineItems).filter((i) =>
    products.get(str(i.productId) ?? "") === "subscription"
  );
  if (ours.length === 0) return "not_ours";
  // With several of our line items, the one that lasts longest decides.
  const item = ours.reduce((a, b) =>
    (Date.parse(String(b.expiryTime)) || 0) > (Date.parse(String(a.expiryTime)) || 0) ? b : a
  );
  const rawState = str(o.subscriptionState) ?? "";
  const state = SUBSCRIPTION_STATES[rawState] ?? "pending";
  const expiresAt = iso(item.expiryTime);
  if (!expiresAt && (state === "active" || state === "grace" || state === "canceled")) {
    return "malformed";
  }
  const offer = rec(item.offerDetails);
  const basePlanId = str(offer.basePlanId);
  const test = o.testPurchase !== undefined && o.testPurchase !== null;
  return {
    purchaseToken: token,
    productId: str(item.productId)!,
    kind: "subscription",
    state,
    basePlanId,
    expiresAt,
    autoRenewing: rec(item.autoRenewingPlan).autoRenewEnabled === true,
    acknowledged: o.acknowledgementState === "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED",
    consumed: false,
    orderId: str(item.latestSuccessfulOrderId) ?? str(o.latestOrderId),
    linkedPurchaseToken: str(o.linkedPurchaseToken),
    quantity: 1,
    refundableQuantity: null,
    obfuscatedAccountId: str(rec(o.externalAccountIdentifiers).obfuscatedExternalAccountId),
    expiredPurchaseToken: str(rec(o.outOfAppPurchaseContext).expiredPurchaseToken),
    test,
    raw: {
      subscriptionState: rawState || null,
      acknowledgementState: str(o.acknowledgementState),
      regionCode: str(o.regionCode)?.slice(0, 8) ?? null,
      basePlanId,
      offerId: str(offer.offerId),
      startTime: iso(o.startTime),
      test,
    },
  };
}

/** A ProductPurchaseV2 for [token] as a ledger record. */
export function fromProduct(
  token: string,
  data: unknown,
  products: Map<string, ProductRole>,
): PurchaseRecord | NotARecord {
  const o = rec(data);
  const ours = list(o.productLineItem).filter((i) =>
    products.get(str(i.productId) ?? "") === "trip_pass"
  );
  if (ours.length === 0) return "not_ours";
  const offers = ours.map((i) => rec(i.productOfferDetails));
  const bought = offers.reduce((sum, d) => sum + (count(d.quantity) ?? 1), 0);
  const refundable = offers.map((d) => count(d.refundableQuantity));
  const notRefunded = refundable.every((n) => n !== null)
    ? refundable.reduce<number>((sum, n) => sum + n!, 0)
    : null;
  // refundableQuantity is the quantity not refunded yet: a refund that happened
  // before the app verified the purchase must not be granted (0 = refunded).
  const quantity = notRefunded === null ? bought : Math.min(bought, notRefunded);
  const rawState = str(rec(o.purchaseStateContext).purchaseState) ?? "";
  const test = o.testPurchaseContext !== undefined && o.testPurchaseContext !== null;
  return {
    purchaseToken: token,
    productId: str(ours[0].productId)!,
    kind: "one_time",
    state: PRODUCT_STATES[rawState] ?? "pending",
    basePlanId: null,
    expiresAt: null,
    autoRenewing: false,
    acknowledged: o.acknowledgementState === "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED",
    consumed: offers.every((d) => d.consumptionState === "CONSUMPTION_STATE_CONSUMED"),
    orderId: str(o.orderId),
    linkedPurchaseToken: null,
    quantity: Math.min(quantity, 1000),
    refundableQuantity: notRefunded,
    obfuscatedAccountId: str(o.obfuscatedExternalAccountId),
    expiredPurchaseToken: null,
    test,
    raw: {
      purchaseState: rawState || null,
      acknowledgementState: str(o.acknowledgementState),
      regionCode: str(o.regionCode)?.slice(0, 8) ?? null,
      purchaseOptionId: str(offers[0].purchaseOptionId),
      offerId: str(offers[0].offerId),
      purchaseCompletionTime: iso(o.purchaseCompletionTime),
      quantity: bought,
      refundableQuantity: notRefunded,
      test,
    },
  };
}

/** Would a subscription in [state] until [expiresAt] give Pro at [now]? */
export function entitles(
  state: PurchaseState | null,
  expiresAt: string | null,
  now: Date,
): boolean {
  if (state !== "active" && state !== "grace" && state !== "canceled") return false;
  const ms = expiresAt ? Date.parse(expiresAt) : NaN;
  return Number.isFinite(ms) && ms > now.getTime();
}
