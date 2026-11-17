/**
 * Edge Function "admob-ssv" (JWT verification OFF: AdMob calls it). See
 * docs/monetization.md.
 *
 *   GET /admob-ssv?ad_network=..&ad_unit=..&reward_amount=..&reward_item=..
 *       &timestamp=..&transaction_id=..&user_id=<supabase uid>&signature=..&key_id=..
 *
 * Verifies AdMob's signature, then grants the user one bonus unit of today's AI
 * plans (admob_grant_reward: deduplicated on transaction_id, daily cap). Answers:
 *   200 granted / duplicate / capped / no_account, or ignored (a valid signature
 *       but nothing to grant: AdMob's "Verify URL" test, another ad unit, no or
 *       unknown user_id, a callback older than 30 days, not configured)
 *   400 not an SSV callback; 403 bad signature
 *   503 keys or database unreachable (AdMob retries up to 5 times)
 * The app never grants anything itself; it only refreshes my_quota_status().
 */
import { KeysUnavailable, verifyQuery } from "./ssv.ts";
import type { FetchFn, VerifierKeys } from "./ssv.ts";

export interface Env {
  get(name: string): string | undefined;
}

export type GrantOutcome = "granted" | "duplicate" | "capped" | "no_account";

export interface GrantResult {
  outcome: GrantOutcome;
  bonus: number;
  bonus_cap: number;
}

export interface SsvLogEntry {
  fn: "admob-ssv";
  status: number;
  ms: number;
  outcome: string;
  reason?: string;
  /** The numeric ad unit id (not personal data). */
  ad_unit?: string;
}

export interface SsvDeps {
  fetch: FetchFn;
  /** public.admob_grant_reward (service role). Rejects on database errors. */
  grant(
    userId: string,
    transactionId: string,
    adUnit: string,
    rewardAmount: number | null,
    rewardItem: string | null,
  ): Promise<GrantResult>;
  env: Env;
  now(): Date;
  keys: { prod: VerifierKeys; test: VerifierKeys };
  log?(entry: SsvLogEntry): void;
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TRANSACTION_ID = /^[A-Za-z0-9_-]{1,128}$/;
/** Older callbacks are refused (admob_rewards rows are kept at least 31 days for dedupe). */
export const MAX_AGE_MS = 30 * 86_400_000;

const json = (status: number, body: unknown) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });

const STATUS: Record<number, string> = {
  400: "INVALID_ARGUMENT",
  403: "PERMISSION_DENIED",
  404: "NOT_FOUND",
  503: "UNAVAILABLE",
};

const error = (code: number, reason: string, message: string) =>
  json(code, { error: { code, status: STATUS[code] ?? "UNKNOWN", message, reason } });

/** The ad unit part AdMob sends (`ca-app-pub-XXXX/1234567890` -> `1234567890`). */
export function adUnitKey(value: string): string {
  const trimmed = value.trim();
  const slash = trimmed.lastIndexOf("/");
  return slash >= 0 ? trimmed.slice(slash + 1) : trimmed;
}

/** ADMOB_REWARDED_AD_UNIT_IDS: comma/space separated, full ids or the numeric part. */
export function parseAdUnits(raw: string | undefined): Set<string> {
  return new Set(
    (raw ?? "").split(/[\s,]+/).map(adUnitKey).filter((s) => /^[0-9]{1,32}$/.test(s)),
  );
}

/**
 * The callback's `timestamp` as epoch ms. AdMob documents milliseconds; seconds
 * and microseconds are recognised by magnitude. Null when unusable.
 */
export function timestampMs(value: string | null): number | null {
  if (value === null || !/^\d{1,19}$/.test(value)) return null;
  const n = Number(value);
  if (n >= 1e9 && n < 1e11) return n * 1000;
  if (n >= 1e11 && n < 1e14) return n;
  if (n >= 1e14 && n < 1e17) return Math.floor(n / 1000);
  return null;
}

/** The raw query string exactly as received (signatures are over it). */
function rawQuery(url: string): string {
  const q = url.indexOf("?");
  if (q < 0) return "";
  const hash = url.indexOf("#", q);
  return url.slice(q + 1, hash < 0 ? undefined : hash);
}

function routeOk(pathname: string): boolean {
  return /^(?:\/functions\/v1)?(?:\/admob-ssv)?\/?$/.test(pathname);
}

export async function handleSsv(req: Request, deps: SsvDeps): Promise<Response> {
  const started = performance.now();
  const log: { outcome: string; reason?: string; ad_unit?: string } = { outcome: "error" };
  let res: Response;
  try {
    res = await dispatch(req, deps, log);
  } catch (e) {
    console.error(`[admob-ssv] failed: ${e instanceof Error ? e.name : typeof e}`);
    log.outcome = "error";
    res = error(503, "upstream_error", "Try again later.");
  }
  const entry: SsvLogEntry = {
    fn: "admob-ssv",
    status: res.status,
    ms: Math.round(performance.now() - started),
    ...log,
  };
  if (deps.log) deps.log(entry);
  else console.log(JSON.stringify(entry));
  return res;
}

async function dispatch(
  req: Request,
  deps: SsvDeps,
  log: { outcome: string; reason?: string; ad_unit?: string },
): Promise<Response> {
  const ignored = (reason: string) => {
    log.outcome = "ignored";
    log.reason = reason;
    return json(200, { ok: true, outcome: "ignored", reason });
  };
  if (req.method !== "GET" || !routeOk(new URL(req.url).pathname)) {
    log.outcome = "not_found";
    return error(404, "not_found", "Not found.");
  }
  const raw = rawQuery(req.url);
  // A bare GET (a reachability check) can't grant anything: answer it.
  if (raw === "") return ignored("no_query");

  let verdict;
  try {
    verdict = await verifyQuery(raw, deps.keys.prod);
  } catch (e) {
    if (!(e instanceof KeysUnavailable)) throw e;
    console.error(`[admob-ssv] ${e.message}`);
    log.outcome = "keys_unavailable";
    return error(503, "upstream_error", "Try again later.");
  }
  if (verdict === "malformed") {
    log.outcome = "malformed";
    return error(400, "bad_request", "Not a signed AdMob callback.");
  }
  if (verdict !== "valid") {
    // Signed with AdMob's published test key: acknowledge, grant nothing.
    const test = await verifyQuery(raw, deps.keys.test).catch(() => "invalid");
    if (test === "valid") return ignored("test_key");
    log.outcome = "bad_signature";
    log.reason = verdict;
    return error(403, "bad_signature", "Invalid signature.");
  }

  const params = new URLSearchParams(raw);
  const adUnits = parseAdUnits(deps.env.get("ADMOB_REWARDED_AD_UNIT_IDS"));
  if (adUnits.size === 0) {
    console.error("[admob-ssv] ADMOB_REWARDED_AD_UNIT_IDS is not set: rewards are not granted");
    return ignored("not_configured");
  }
  const adUnit = adUnitKey(params.get("ad_unit") ?? "");
  if (/^[0-9]{1,32}$/.test(adUnit)) log.ad_unit = adUnit;
  if (!adUnits.has(adUnit)) return ignored("ad_unit_not_allowed");
  const userId = params.get("user_id") ?? "";
  if (!UUID.test(userId)) return ignored("no_user");
  const transactionId = params.get("transaction_id") ?? "";
  if (!TRANSACTION_ID.test(transactionId)) return ignored("no_transaction");
  const at = timestampMs(params.get("timestamp"));
  if (at !== null && deps.now().getTime() - at > MAX_AGE_MS) return ignored("stale");

  const amount = Number(params.get("reward_amount"));
  const item = params.get("reward_item");
  let result: GrantResult;
  try {
    result = await deps.grant(
      userId.toLowerCase(),
      transactionId,
      adUnit,
      Number.isInteger(amount) && amount >= 0 && amount < 1e9 ? amount : null,
      item ? item.slice(0, 100) : null,
    );
  } catch (e) {
    // Only our own SafeError messages are logged (no ids, no URLs).
    const what = e instanceof Error ? (e.name === "SafeError" ? e.message : e.name) : typeof e;
    console.error(`[admob-ssv] grant failed: ${what}`);
    log.outcome = "db_unavailable";
    return error(503, "upstream_error", "Try again later.");
  }
  log.outcome = result.outcome;
  return json(200, { ok: true, ...result });
}
