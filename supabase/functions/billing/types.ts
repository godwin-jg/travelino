/** Read-only environment; `Deno.env` satisfies it. */
export interface Env {
  get(name: string): string | undefined;
}

export type FetchFn = (input: string | URL | Request, init?: RequestInit) => Promise<Response>;

/** play_purchases.kind */
export type Kind = "subscription" | "one_time";

/** play_purchases.state */
export type PurchaseState =
  | "active"
  | "grace"
  | "on_hold"
  | "paused"
  | "canceled"
  | "expired"
  | "refunded"
  | "pending";

/** What a configured Play product grants (secret PLAY_PRODUCT_IDS). */
export type ProductRole = "subscription" | "trip_pass";

/** A Google Play purchase as read from the Play Developer API, ready to record. */
export interface PurchaseRecord {
  purchaseToken: string;
  productId: string;
  kind: Kind;
  state: PurchaseState;
  basePlanId: string | null;
  /** Subscription expiry (ISO); null for one-time products. */
  expiresAt: string | null;
  autoRenewing: boolean;
  acknowledged: boolean;
  consumed: boolean;
  orderId: string | null;
  linkedPurchaseToken: string | null;
  /** Units bought (one-time products; 1 otherwise). */
  quantity: number;
  /** Units not refunded (one-time products, refundableQuantity), when Google gives it. */
  refundableQuantity: number | null;
  /** obfuscatedExternalAccountId set by the app at purchase time, when present. */
  obfuscatedAccountId: string | null;
  /** outOfAppPurchaseContext.expiredPurchaseToken (resubscribe from the Play Store). */
  expiredPurchaseToken: string | null;
  /** A license tester's purchase. */
  test: boolean;
  /** Small, PII-free subset of Google's response stored with the row. */
  raw: Record<string, unknown>;
}

/** A play_purchases row (billing_get_purchase). */
export interface StoredPurchase {
  userId: string;
  productId: string;
  kind: Kind;
  state: PurchaseState;
  expiresAt: string | null;
  acknowledged: boolean;
  consumed: boolean;
  granted: boolean;
  quantity: number;
  checkedAt: string;
}

export type UpsertOutcome = "recorded" | "stale" | "other_account" | "mismatch" | "no_account";

/** billing_upsert_purchase's result. */
export interface UpsertResult {
  outcome: UpsertOutcome;
  state: PurchaseState | null;
  expiresAt: string | null;
  acknowledged: boolean;
  consumed: boolean;
  newlyGranted: boolean;
}

/** One row of my_entitlements() / billing_entitlements(p_user_id). */
export interface Entitlements {
  is_pro: boolean;
  source: "subscription" | "trip_pass" | "promo" | null;
  expires_at: string | null;
  auto_renewing: boolean | null;
  product_id: string | null;
  base_plan_id: string | null;
  subscription_state: PurchaseState | null;
}

/** The part of consume_api_quota's row the billing function reads. */
export interface QuotaRow {
  allowed: boolean;
  scope?: string | null;
  resets_at?: string | null;
}

/** The billing RPCs of migration 036 (service role). */
export interface BillingStore {
  getPurchase(token: string): Promise<StoredPurchase | null>;
  upsertPurchase(userId: string, record: PurchaseRecord, checkedAt: Date): Promise<UpsertResult>;
  setFlags(token: string, flags: { acknowledged?: boolean; consumed?: boolean }): Promise<void>;
  markRefunded(
    token: string,
    remainingQuantity?: number | null,
  ): Promise<"refunded" | "partial" | "unchanged" | "not_found">;
  markReplaced(token: string): Promise<boolean>;
  /**
   * A Trip Pass Google voided: refunds the recorded purchase, or remembers the
   * token (no account has it yet) so it never grants.
   */
  noteVoided(token: string): Promise<"refunded" | "noted">;
  entitlements(userId: string): Promise<Entitlements>;
  /** One unit of the billing_verify bucket: a Play API read made for this user. */
  chargeVerify(userId: string): Promise<QuotaRow>;
}

/** One JSON log line per request: ids and states only, never tokens or user ids. */
export interface LogEntry {
  fn: "billing" | "billing-rtdn";
  route: string;
  status: number;
  ms: number;
  outcome?: string;
  product?: string;
  kind?: Kind;
  state?: string;
  /** Notification type (RTDN). */
  type?: string;
  /** First 12 hex chars of SHA-256(purchase token), to correlate lines. */
  ref?: string;
}

/** Caches OAuth access tokens per service account (in memory, per isolate). */
export interface TokenStore {
  get(key: string): { token: string; expiresAt: number } | undefined;
  set(key: string, value: { token: string; expiresAt: number }): void;
  delete(key: string): void;
  inflight: Map<string, Promise<string>>;
}

/** Everything the handlers touch outside the request, injectable for tests. */
export interface BillingDeps {
  /** Google OAuth and Play Developer API calls. */
  fetch: FetchFn;
  /**
   * Verifies a Supabase access token: the user id, or null when the token is
   * invalid / not a signed-in user's. Rejects only when verification could not run.
   */
  verifyUser(token: string): Promise<string | null>;
  store: BillingStore;
  env: Env;
  now(): Date;
  tokens: TokenStore;
  log?(entry: LogEntry): void;
}
