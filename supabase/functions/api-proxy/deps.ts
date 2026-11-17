/** Production dependencies: Supabase auth, the quota RPC and the Unsplash cache table. */
import { createClient, isAuthRetryableFetchError } from "@supabase/supabase-js";
import { SafeError } from "./http.ts";
import type {
  Deps,
  Env,
  PlanQuotaRow,
  QuotaRow,
  UnsplashCacheEntry,
  UnsplashPhoto,
} from "./types.ts";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const CLIENT_OPTIONS = {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
} as const;

type EdgeRuntimeGlobal = { EdgeRuntime?: { waitUntil(promise: Promise<unknown>): void } };

export function createProductionDeps(env: Env): Deps {
  const url = env.get("SUPABASE_URL") ?? "";
  const anonKey = env.get("SUPABASE_ANON_KEY") ?? "";
  const serviceKey = env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  // Verifies user tokens (signature via JWKS, or the auth server for HS256 tokens).
  const auth = url && anonKey ? createClient(url, anonKey, CLIENT_OPTIONS) : null;
  // Quota RPC and cache table: EXECUTE / table access is granted to service_role only.
  const admin = url && serviceKey ? createClient(url, serviceKey, CLIENT_OPTIONS) : null;

  const edge = (globalThis as EdgeRuntimeGlobal).EdgeRuntime;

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

    async consumeQuota(userId, bucket, units) {
      if (!admin) throw new SafeError("SUPABASE_SERVICE_ROLE_KEY not set");
      const { data, error } = await admin.rpc("consume_api_quota", {
        p_user_id: userId,
        p_bucket: bucket,
        p_units: units,
      });
      if (error) throw new SafeError(`consume_api_quota failed (${error.code ?? "no code"})`);
      const row: unknown = Array.isArray(data) ? data[0] : data;
      if (typeof row !== "object" || row === null || !("allowed" in row)) {
        throw new SafeError("consume_api_quota returned no row");
      }
      return row as QuotaRow;
    },

    async consumePlanQuota(userId) {
      if (!admin) throw new SafeError("SUPABASE_SERVICE_ROLE_KEY not set");
      const { data, error } = await admin.rpc("consume_ai_plan_quota", { p_user_id: userId });
      if (error) throw new SafeError(`consume_ai_plan_quota failed (${error.code ?? "no code"})`);
      const row: unknown = Array.isArray(data) ? data[0] : data;
      if (typeof row !== "object" || row === null || !("allowed" in row)) {
        throw new SafeError("consume_ai_plan_quota returned no row");
      }
      return row as PlanQuotaRow;
    },

    async refundPlanQuota(userId, sessionId) {
      if (!admin) throw new SafeError("SUPABASE_SERVICE_ROLE_KEY not set");
      const { data, error } = await admin.rpc("refund_ai_plan_quota", {
        p_user_id: userId,
        p_session_id: sessionId,
      });
      if (error) throw new SafeError(`refund_ai_plan_quota failed (${error.code ?? "no code"})`);
      return data === true;
    },

    unsplashCache: {
      async get(queryKey): Promise<UnsplashCacheEntry | null> {
        if (!admin) return null;
        const { data, error } = await admin
          .from("unsplash_cache")
          .select("photo, fetched_at")
          .eq("query_key", queryKey)
          .maybeSingle();
        if (error) throw new SafeError(`unsplash_cache read failed (${error.code ?? "no code"})`);
        if (!data) return null;
        return { photo: data.photo as UnsplashPhoto, fetched_at: data.fetched_at as string };
      },
      async put(queryKey, photo) {
        if (!admin) return;
        const { error } = await admin
          .from("unsplash_cache")
          .upsert(
            { query_key: queryKey, photo, fetched_at: new Date().toISOString() },
            { onConflict: "query_key" },
          );
        if (error) throw new SafeError(`unsplash_cache write failed (${error.code ?? "no code"})`);
      },
    },

    env,
    now: () => new Date(),
    waitUntil: edge ? (promise) => edge.waitUntil(promise) : undefined,
  };
}
