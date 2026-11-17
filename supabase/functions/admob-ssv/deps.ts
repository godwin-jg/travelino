/** Production dependencies: real fetch, AdMob's key servers, the admob_grant_reward RPC. */
import { createClient } from "@supabase/supabase-js";
import type { Env, GrantOutcome, GrantResult, SsvDeps } from "./handler.ts";
import { PROD_KEYS_URL, TEST_KEYS_URL, VerifierKeys } from "./ssv.ts";

/** An error whose message is safe to log. */
export class SafeError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "SafeError";
  }
}

const CLIENT_OPTIONS = {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
} as const;

const OUTCOMES = new Set<GrantOutcome>(["granted", "duplicate", "capped", "no_account"]);

const realFetch: SsvDeps["fetch"] = (input, init) => fetch(input, init);

/** One key cache per isolate. */
const KEYS = {
  prod: new VerifierKeys(PROD_KEYS_URL, realFetch, Date.now),
  test: new VerifierKeys(TEST_KEYS_URL, realFetch, Date.now),
};

export function createProductionDeps(env: Env): SsvDeps {
  const url = env.get("SUPABASE_URL") ?? "";
  const serviceKey = env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  // admob_grant_reward is executable by service_role only.
  const admin = url && serviceKey ? createClient(url, serviceKey, CLIENT_OPTIONS) : null;
  return {
    fetch: realFetch,
    async grant(userId, transactionId, adUnit, rewardAmount, rewardItem): Promise<GrantResult> {
      if (!admin) throw new SafeError("SUPABASE_SERVICE_ROLE_KEY not set");
      const { data, error } = await admin.rpc("admob_grant_reward", {
        p_user_id: userId,
        p_transaction_id: transactionId,
        p_ad_unit: adUnit,
        p_reward_amount: rewardAmount,
        p_reward_item: rewardItem,
      });
      if (error) throw new SafeError(`admob_grant_reward failed (${error.code ?? "no code"})`);
      const row = (Array.isArray(data) ? data[0] : data) as Record<string, unknown> | null;
      if (!row || !OUTCOMES.has(row.outcome as GrantOutcome)) {
        throw new SafeError("admob_grant_reward returned no row");
      }
      return {
        outcome: row.outcome as GrantOutcome,
        bonus: Number(row.bonus ?? 0),
        bonus_cap: Number(row.bonus_cap ?? 0),
      };
    },
    env,
    now: () => new Date(),
    keys: KEYS,
  };
}
