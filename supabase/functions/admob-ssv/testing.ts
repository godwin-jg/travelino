// Shared fakes for the admob-ssv tests. Not deployed.
import { handleSsv } from "./handler.ts";
import type { GrantOutcome, GrantResult, SsvDeps, SsvLogEntry } from "./handler.ts";
import { PROD_KEYS_URL, TEST_KEYS_URL, VerifierKeys } from "./ssv.ts";
import type { FetchFn } from "./ssv.ts";

export const USER_ID = "11111111-2222-4333-8444-555555555555";
export const GHOST_ID = "99999999-0000-4000-8000-000000000000";
/** Our rewarded ad unit (full id in the secret, numeric part in callbacks). */
export const AD_UNIT_FULL = "ca-app-pub-1234567890123456/9876543210";
export const AD_UNIT = "9876543210";
/** Google's sample rewarded ad unit for Android. */
export const GOOGLE_TEST_AD_UNIT = "5224354917";

export interface SigningKey {
  keyId: string;
  privateKey: CryptoKey;
  spkiBase64: string;
}

export async function signingKey(keyId: string): Promise<SigningKey> {
  const pair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, [
    "sign",
    "verify",
  ]);
  const spki = new Uint8Array(await crypto.subtle.exportKey("spki", pair.publicKey));
  let bin = "";
  for (const b of spki) bin += String.fromCharCode(b);
  return { keyId, privateKey: pair.privateKey, spkiBase64: btoa(bin) };
}

/** IEEE P1363 r||s -> DER, as AdMob sends signatures. */
export function p1363ToDer(sig: Uint8Array): Uint8Array {
  const int = (bytes: Uint8Array) => {
    let i = 0;
    while (i < bytes.length - 1 && bytes[i] === 0) i++;
    const body = bytes.subarray(i);
    return body[0] & 0x80 ? [0x02, body.length + 1, 0, ...body] : [0x02, body.length, ...body];
  };
  const r = int(sig.subarray(0, 32));
  const s = int(sig.subarray(32));
  return new Uint8Array([0x30, r.length + s.length, ...r, ...s]);
}

export function base64(bytes: Uint8Array, { urlSafe = true, padding = false } = {}): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  let out = btoa(bin);
  if (urlSafe) out = out.replaceAll("+", "-").replaceAll("/", "_");
  return padding ? out : out.replace(/=+$/, "");
}

export interface CallbackOptions {
  adUnit?: string;
  userId?: string | null;
  transactionId?: string | null;
  timestamp?: string;
  rewardAmount?: string;
  rewardItem?: string;
  customData?: string;
}

/** The unsigned part of a callback, parameters in alphabetical order like AdMob's. */
export function callbackQuery(o: CallbackOptions = {}, now = Date.UTC(2026, 10, 17, 12)): string {
  const parts: [string, string][] = [
    ["ad_network", "5450213213286189855"],
    ["ad_unit", o.adUnit ?? AD_UNIT],
  ];
  if (o.customData !== undefined) parts.push(["custom_data", o.customData]);
  parts.push(
    ["reward_amount", o.rewardAmount ?? "1"],
    ["reward_item", o.rewardItem ?? "plan"],
    ["timestamp", o.timestamp ?? String(now)],
  );
  if (o.transactionId !== null) {
    parts.push(["transaction_id", o.transactionId ?? "18fa792de1bca816048293fc71035638"]);
  }
  if (o.userId !== null) parts.push(["user_id", o.userId ?? USER_ID]);
  return parts.map(([k, v]) => `${k}=${encodeURIComponent(v)}`).join("&");
}

/**
 * Signs [query] like AdMob: ECDSA P-256 SHA-256 over [signedText] (default: the
 * query itself), DER, web-safe base64; then appends signature and key_id.
 */
export async function signQuery(
  query: string,
  key: SigningKey,
  opts: { signedText?: string; urlSafe?: boolean; padding?: boolean; keyId?: string } = {},
): Promise<string> {
  const raw = new Uint8Array(
    await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      key.privateKey,
      new TextEncoder().encode(opts.signedText ?? query),
    ),
  );
  const signature = base64(p1363ToDer(raw), {
    urlSafe: opts.urlSafe ?? true,
    padding: opts.padding,
  });
  const encoded = opts.urlSafe === false ? encodeURIComponent(signature) : signature;
  return `${query}&signature=${encoded}&key_id=${opts.keyId ?? key.keyId}`;
}

/** Serves verifier-keys.json and verifier-keys-test.json from in-memory keys. */
export class FakeKeyServer {
  prod: SigningKey[] = [];
  test: SigningKey[] = [];
  calls: string[] = [];
  fail: number | "network" | null = null;

  fetch: FetchFn = (input) => {
    const url = String(input instanceof Request ? input.url : input);
    this.calls.push(url);
    if (this.fail === "network") return Promise.reject(new TypeError("connection refused"));
    if (typeof this.fail === "number") {
      return Promise.resolve(new Response("oops", { status: this.fail }));
    }
    const keys = url === PROD_KEYS_URL ? this.prod : url === TEST_KEYS_URL ? this.test : null;
    if (!keys) return Promise.resolve(new Response("not found", { status: 404 }));
    return Promise.resolve(Response.json({
      keys: keys.map((k) => ({
        keyId: Number(k.keyId),
        pem: `-----BEGIN PUBLIC KEY-----\n${k.spkiBase64}\n-----END PUBLIC KEY-----`,
        base64: k.spkiBase64,
      })),
    }));
  };

  count(url = PROD_KEYS_URL): number {
    return this.calls.filter((c) => c === url).length;
  }
}

/** In-memory twin of public.admob_grant_reward. */
export class FakeGrants {
  users = new Set([USER_ID]);
  seen = new Set<string>();
  bonus = new Map<string, number>();
  cap = 3;
  failure: Error | null = null;
  calls: Parameters<SsvDeps["grant"]>[] = [];

  grant: SsvDeps["grant"] = (...args) => {
    this.calls.push(args);
    if (this.failure) return Promise.reject(this.failure);
    const [userId, transactionId] = args;
    const result = (outcome: GrantOutcome): Promise<GrantResult> =>
      Promise.resolve({ outcome, bonus: this.bonus.get(userId) ?? 0, bonus_cap: this.cap });
    if (!this.users.has(userId)) return result("no_account");
    if (this.seen.has(transactionId)) return result("duplicate");
    this.seen.add(transactionId);
    const units = this.bonus.get(userId) ?? 0;
    if (units + 1 > this.cap) return result("capped");
    this.bonus.set(userId, units + 1);
    return result("granted");
  };
}

export interface Harness {
  deps: SsvDeps;
  keyServer: FakeKeyServer;
  grants: FakeGrants;
  logs: SsvLogEntry[];
  clock: { now: number };
  prodKey: SigningKey;
  testKey: SigningKey;
  /** GET /admob-ssv?<query>. */
  call(query: string, init?: { method?: string; path?: string }): Promise<Response>;
  /** A signed default callback (with overrides). */
  signed(o?: CallbackOptions): Promise<string>;
}

export async function harness(
  opts: { env?: Record<string, string | undefined> } = {},
): Promise<Harness> {
  const keyServer = new FakeKeyServer();
  const prodKey = await signingKey("3335741209");
  const testKey = await signingKey("2865693322");
  keyServer.prod.push(prodKey);
  keyServer.test.push(testKey);
  const grants = new FakeGrants();
  const logs: SsvLogEntry[] = [];
  const clock = { now: Date.UTC(2026, 10, 17, 12) };
  const env: Record<string, string | undefined> = {
    ADMOB_REWARDED_AD_UNIT_IDS: `${AD_UNIT_FULL}, ca-app-pub-1234567890123456/1111111111`,
    ...opts.env,
  };
  const deps: SsvDeps = {
    fetch: keyServer.fetch,
    grant: grants.grant,
    env: { get: (name) => env[name] },
    now: () => new Date(clock.now),
    keys: {
      prod: new VerifierKeys(PROD_KEYS_URL, keyServer.fetch, () => clock.now),
      test: new VerifierKeys(TEST_KEYS_URL, keyServer.fetch, () => clock.now),
    },
    log: (entry) => logs.push(entry),
  };
  return {
    deps,
    keyServer,
    grants,
    logs,
    clock,
    prodKey,
    testKey,
    call(query, { method = "GET", path = "/admob-ssv" } = {}) {
      return handleSsv(
        new Request(`https://project.supabase.co${path}${query === "" ? "" : `?${query}`}`, {
          method,
        }),
        deps,
      );
    },
    signed(o = {}) {
      return signQuery(callbackQuery(o, clock.now), prodKey);
    },
  };
}
