/**
 * Production dependencies of the billing and billing-rtdn functions: Supabase
 * auth (user tokens), the billing RPCs of migration 036 (service role), real
 * fetch, and an in-memory OAuth token cache shared by the isolate's requests.
 */
import { createClient, isAuthRetryableFetchError } from "@supabase/supabase-js";
import type { SupabaseClient } from "@supabase/supabase-js";
import { memoryTokenStore } from "./google_auth.ts";
import { SafeError } from "./http.ts";
import type {
  BillingDeps,
  BillingStore,
  Entitlements,
  Env,
  Kind,
  PurchaseState,
  QuotaRow,
  StoredPurchase,
  UpsertOutcome,
  UpsertResult,
} from "./types.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const CLIENT_OPTIONS = {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
} as const;

/** One cache per isolate: requests reuse Google access tokens until they near expiry. */
const TOKENS = memoryTokenStore();

type Row = Record<string, unknown>;

function firstRow(data: unknown): Row | null {
  const row = Array.isArray(data) ? data[0] : data;
  return typeof row === "object" && row !== null ? row as Row : null;
}

const text = (v: unknown): string | null => typeof v === "string" ? v : null;

export function createStore(admin: SupabaseClient | null): BillingStore {
  async function rpc(name: string, args: Record<string, unknown>): Promise<unknown> {
    if (!admin) throw new SafeError("SUPABASE_SERVICE_ROLE_KEY not set");
    const { data, error } = await admin.rpc(name, args);
    if (error) throw new SafeError(`${name} failed (${error.code ?? "no code"})`);
    return data;
  }

  return {
    async getPurchase(token): Promise<StoredPurchase | null> {
      const row = firstRow(await rpc("billing_get_purchase", { p_purchase_token: token }));
      if (!row || typeof row.user_id !== "string") return null;
      return {
        userId: row.user_id,
        productId: String(row.product_id),
        kind: row.kind as Kind,
        state: row.state as PurchaseState,
        expiresAt: text(row.expires_at),
        acknowledged: row.acknowledged === true,
        consumed: row.consumed === true,
        granted: row.granted === true,
        quantity: Number(row.quantity ?? 1),
        checkedAt: String(row.checked_at),
      };
    },

    async upsertPurchase(userId, r, checkedAt): Promise<UpsertResult> {
      const row = firstRow(
        await rpc("billing_upsert_purchase", {
          p_user_id: userId,
          p_purchase_token: r.purchaseToken,
          p_product_id: r.productId,
          p_kind: r.kind,
          p_state: r.state,
          p_base_plan_id: r.basePlanId,
          p_expires_at: r.expiresAt,
          p_auto_renewing: r.autoRenewing,
          p_acknowledged: r.acknowledged,
          p_consumed: r.consumed,
          p_order_id: r.orderId,
          p_linked_purchase_token: r.linkedPurchaseToken,
          p_quantity: r.quantity,
          p_raw: r.raw,
          p_checked_at: checkedAt.toISOString(),
        }),
      );
      if (!row || typeof row.outcome !== "string") {
        throw new SafeError("billing_upsert_purchase returned no row");
      }
      return {
        outcome: row.outcome as UpsertOutcome,
        state: text(row.state) as PurchaseState | null,
        expiresAt: text(row.expires_at),
        acknowledged: row.acknowledged === true,
        consumed: row.consumed === true,
        newlyGranted: row.newly_granted === true,
      };
    },

    async setFlags(token, flags) {
      await rpc("billing_set_flags", {
        p_purchase_token: token,
        p_acknowledged: flags.acknowledged ?? null,
        p_consumed: flags.consumed ?? null,
      });
    },

    async markRefunded(token, remainingQuantity) {
      const row = firstRow(
        await rpc("billing_mark_refunded", {
          p_purchase_token: token,
          p_remaining_quantity: remainingQuantity ?? null,
        }),
      );
      const outcome = row?.outcome;
      if (
        outcome !== "refunded" && outcome !== "partial" && outcome !== "unchanged" &&
        outcome !== "not_found"
      ) {
        throw new SafeError("billing_mark_refunded returned no outcome");
      }
      return outcome;
    },

    async markReplaced(token) {
      return (await rpc("billing_mark_replaced", { p_purchase_token: token })) === true;
    },

    async noteVoided(token) {
      const outcome = await rpc("billing_note_voided", { p_purchase_token: token });
      if (outcome !== "refunded" && outcome !== "noted") {
        throw new SafeError("billing_note_voided returned no outcome");
      }
      return outcome;
    },

    async entitlements(userId): Promise<Entitlements> {
      const row = firstRow(await rpc("billing_entitlements", { p_user_id: userId }));
      if (!row) throw new SafeError("billing_entitlements returned no row");
      return {
        is_pro: row.is_pro === true,
        source: text(row.source) as Entitlements["source"],
        expires_at: text(row.expires_at),
        auto_renewing: typeof row.auto_renewing === "boolean" ? row.auto_renewing : null,
        product_id: text(row.product_id),
        base_plan_id: text(row.base_plan_id),
        subscription_state: text(row.subscription_state) as PurchaseState | null,
      };
    },

    async chargeVerify(userId): Promise<QuotaRow> {
      const row = firstRow(
        await rpc("consume_api_quota", {
          p_user_id: userId,
          p_bucket: "billing_verify",
          p_units: 1,
        }),
      );
      if (!row || !("allowed" in row)) throw new SafeError("consume_api_quota returned no row");
      return row as unknown as QuotaRow;
    },
  };
}

export function createProductionDeps(env: Env): BillingDeps {
  const url = env.get("SUPABASE_URL") ?? "";
  const anonKey = env.get("SUPABASE_ANON_KEY") ?? "";
  const serviceKey = env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  // Verifies user tokens (signature via JWKS, or the auth server for HS256 tokens).
  const auth = url && anonKey ? createClient(url, anonKey, CLIENT_OPTIONS) : null;
  // The billing RPCs are executable by service_role only.
  const admin = url && serviceKey ? createClient(url, serviceKey, CLIENT_OPTIONS) : null;

  return {
    fetch: (input, init) => fetch(input, init),

    async verifyUser(token) {
      if (!auth) throw new SafeError("SUPABASE_URL / SUPABASE_ANON_KEY not set");
      const { data, error } = await auth.auth.getClaims(token);
      if (error) {
        if (isAuthRetryableFetchError(error)) throw new SafeError("auth server unreachable");
        return null;
      }
      const claims = data?.claims;
      // Only signed-in users: not the anon key, not anonymous sign-ins.
      if (!claims || claims.role !== "authenticated" || claims.is_anonymous === true) return null;
      const sub = claims.sub;
      return typeof sub === "string" && UUID.test(sub) ? sub : null;
    },

    store: createStore(admin),
    env,
    now: () => new Date(),
    tokens: TOKENS,
  };
}
