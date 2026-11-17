/**
 * AdMob rewarded-ad server-side verification (developers.google.com/admob/android/ssv):
 * the callback's query string up to "&signature=" is signed with ECDSA P-256 /
 * SHA-256; `signature` (web-safe base64 of a DER signature) and `key_id` are the
 * last two parameters, in that order. Public keys are published at
 * https://www.gstatic.com/admob/reward/verifier-keys.json and must not be cached
 * for more than 24 hours. Mirrors Google's Tink RewardedAdsVerifier.
 */

export const PROD_KEYS_URL = "https://www.gstatic.com/admob/reward/verifier-keys.json";
/** AdMob's published test keys (Tink's test vectors); never grants anything here. */
export const TEST_KEYS_URL = "https://www.gstatic.com/admob/reward/verifier-keys-test.json";

const KEYS_MAX_AGE_MS = 24 * 3_600_000;
/** An unknown key id triggers at most one refresh per minute. */
const MISS_REFRESH_MS = 60_000;
const KEYS_TIMEOUT_MS = 5_000;

export type FetchFn = (input: string | URL | Request, init?: RequestInit) => Promise<Response>;

/** The verifier keys couldn't be fetched (AdMob retries the callback). */
export class KeysUnavailable extends Error {
  constructor(message: string) {
    super(message);
    this.name = "KeysUnavailable";
  }
}

/** Standard or URL-safe base64, padding optional. Throws on bad input. */
export function base64Decode(text: string): Uint8Array<ArrayBuffer> {
  const clean = text.replace(/\s+/g, "").replaceAll("-", "+").replaceAll("_", "/");
  const padded = clean + "=".repeat((4 - (clean.length % 4)) % 4);
  return Uint8Array.from(atob(padded), (c) => c.charCodeAt(0));
}

export interface SignedQuery {
  /** The signed part: everything before "&signature=". */
  message: string;
  signature: Uint8Array;
  keyId: string;
}

/** Splits a raw callback query; null when it isn't signed the way AdMob signs. */
export function splitSignedQuery(rawQuery: string): SignedQuery | null {
  const marker = "&signature=";
  const at = rawQuery.lastIndexOf(marker);
  if (at <= 0) return null;
  const rest = rawQuery.slice(at + marker.length);
  const keyAt = rest.indexOf("&key_id=");
  if (keyAt <= 0) return null;
  const keyId = rest.slice(keyAt + "&key_id=".length);
  if (!/^\d{1,20}$/.test(keyId)) return null;
  let signature: Uint8Array;
  try {
    signature = base64Decode(decodeURIComponent(rest.slice(0, keyAt)));
  } catch {
    return null;
  }
  if (signature.length < 8 || signature.length > 80) return null;
  return { message: rawQuery.slice(0, at), signature, keyId };
}

/**
 * A DER ECDSA signature (SEQUENCE { INTEGER r, INTEGER s }) as IEEE P1363
 * r || s, [size] bytes each: the form WebCrypto verifies. Null when malformed.
 */
export function derToP1363(der: Uint8Array, size = 32): Uint8Array<ArrayBuffer> | null {
  let i = 0;
  if (der[i++] !== 0x30) return null;
  let length = der[i++];
  if (length === 0x81) length = der[i++];
  if (length === undefined || length !== der.length - i) return null;
  const out = new Uint8Array(size * 2);
  for (let part = 0; part < 2; part++) {
    if (der[i++] !== 0x02) return null;
    const n = der[i++];
    if (n === undefined || n < 1 || n > size + 1 || i + n > der.length) return null;
    let int = der.subarray(i, i + n);
    i += n;
    while (int.length > 1 && int[0] === 0) int = int.subarray(1);
    if (int.length > size) return null;
    out.set(int, part * size + (size - int.length));
  }
  return i === der.length ? out : null;
}

/** AdMob's verifier keys, fetched on demand and cached for at most 24 hours. */
export class VerifierKeys {
  #keys: Map<string, CryptoKey> | null = null;
  #fetchedAt = 0;
  #inflight: Promise<void> | null = null;

  constructor(
    private readonly url: string,
    private readonly fetchFn: FetchFn,
    private readonly now: () => number,
  ) {}

  /** The key for [keyId], or null when AdMob doesn't publish it. Throws KeysUnavailable. */
  async get(keyId: string): Promise<CryptoKey | null> {
    if (!this.#keys || this.now() - this.#fetchedAt > KEYS_MAX_AGE_MS) await this.#refresh();
    let key = this.#keys!.get(keyId);
    // Keys rotate: an unknown id may be a new key.
    if (!key && this.now() - this.#fetchedAt > MISS_REFRESH_MS) {
      await this.#refresh();
      key = this.#keys!.get(keyId);
    }
    return key ?? null;
  }

  #refresh(): Promise<void> {
    this.#inflight ??= this.#load().finally(() => (this.#inflight = null));
    return this.#inflight;
  }

  async #load(): Promise<void> {
    try {
      this.#keys = await this.#fetchKeys();
      this.#fetchedAt = this.now();
    } catch (e) {
      // A failed refresh for an unknown key id keeps the current keys while they
      // are fresh; keys older than 24 hours are never used (AdMob's rule).
      if (this.#keys && this.now() - this.#fetchedAt <= KEYS_MAX_AGE_MS) return;
      this.#keys = null;
      throw e instanceof KeysUnavailable ? e : new KeysUnavailable("verifier keys unusable");
    }
  }

  async #fetchKeys(): Promise<Map<string, CryptoKey>> {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), KEYS_TIMEOUT_MS);
    let res: Response;
    try {
      res = await this.fetchFn(this.url, {
        headers: { accept: "application/json" },
        signal: controller.signal,
      });
    } catch {
      throw new KeysUnavailable("verifier keys unreachable");
    } finally {
      clearTimeout(timer);
    }
    if (!res.ok) {
      await res.body?.cancel().catch(() => {});
      throw new KeysUnavailable(`verifier keys answered ${res.status}`);
    }
    const data = await res.json().catch(() => null) as { keys?: unknown } | null;
    const keys = new Map<string, CryptoKey>();
    for (const entry of Array.isArray(data?.keys) ? data!.keys as Record<string, unknown>[] : []) {
      const id = entry?.keyId;
      if ((typeof id !== "number" && typeof id !== "string") || typeof entry.base64 !== "string") {
        continue;
      }
      try {
        keys.set(
          String(id),
          await crypto.subtle.importKey(
            "spki",
            base64Decode(entry.base64),
            { name: "ECDSA", namedCurve: "P-256" },
            false,
            ["verify"],
          ),
        );
      } catch {
        // Skip a key we can't import; the others still work.
      }
    }
    if (keys.size === 0) throw new KeysUnavailable("verifier keys: none usable");
    return keys;
  }
}

export type Verdict = "valid" | "invalid" | "unknown_key" | "malformed";

const encoder = new TextEncoder();

function verifyBytes(key: CryptoKey, signature: Uint8Array<ArrayBuffer>, text: string) {
  return crypto.subtle.verify(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    signature,
    encoder.encode(text),
  );
}

/**
 * Checks a raw callback query against [keys]. The signed text is tried as
 * received and, like Tink (java.net.URI#getQuery), percent-decoded.
 */
export async function verifyQuery(rawQuery: string, keys: VerifierKeys): Promise<Verdict> {
  const signed = splitSignedQuery(rawQuery);
  if (!signed) return "malformed";
  const key = await keys.get(signed.keyId);
  if (!key) return "unknown_key";
  const signature = derToP1363(signed.signature);
  if (!signature) return "invalid";
  if (await verifyBytes(key, signature, signed.message)) return "valid";
  let decoded: string;
  try {
    decoded = decodeURIComponent(signed.message);
  } catch {
    return "invalid";
  }
  return decoded !== signed.message && await verifyBytes(key, signature, decoded)
    ? "valid"
    : "invalid";
}
