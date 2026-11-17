/**
 * Google OAuth 2.0 for a service account, without a client library
 * (https://developers.google.com/identity/protocols/oauth2/service-account):
 * an RS256-signed JWT assertion is exchanged at the token endpoint for an access
 * token, which is cached in memory until 5 minutes before it expires.
 */
import { base64Decode, base64UrlEncode, fetchWithTimeout, SafeError } from "./http.ts";
import type { FetchFn, TokenStore } from "./types.ts";

export const TOKEN_URL = "https://oauth2.googleapis.com/token";
export const PLAY_SCOPE = "https://www.googleapis.com/auth/androidpublisher";
const JWT_LIFETIME_S = 3600;
const REFRESH_MARGIN_MS = 5 * 60_000;
const TOKEN_TIMEOUT_MS = 10_000;

export interface ServiceAccount {
  clientEmail: string;
  privateKeyPem: string;
  privateKeyId: string | null;
}

/** The service account can't get a token (bad key, revoked, wrong secret): fix the configuration. */
export class GoogleAuthError extends SafeError {
  constructor(message: string) {
    super(message);
    this.name = "GoogleAuthError";
  }
}

/** The token endpoint couldn't be reached or failed on Google's side: try again later. */
export class GoogleUnavailable extends SafeError {
  constructor(message: string) {
    super(message);
    this.name = "GoogleUnavailable";
  }
}

/**
 * GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: the key file's JSON on one line, or the key
 * file base64-encoded (easier to keep on one line in an env file). Null when
 * it's missing or not a usable service-account key.
 */
export function parseServiceAccount(raw: string | undefined): ServiceAccount | null {
  const text = (raw ?? "").trim();
  if (text === "") return null;
  let json: unknown;
  try {
    json = JSON.parse(
      text.startsWith("{")
        ? text
        : new TextDecoder("utf-8", { fatal: true }).decode(base64Decode(text)),
    );
  } catch {
    return null;
  }
  if (typeof json !== "object" || json === null || Array.isArray(json)) return null;
  const o = json as Record<string, unknown>;
  if (o.type !== undefined && o.type !== "service_account") return null;
  const email = o.client_email;
  const key = o.private_key;
  const keyId = o.private_key_id;
  if (typeof email !== "string" || !/^[^@\s]+@[^@\s]+$/.test(email)) return null;
  if (typeof key !== "string") return null;
  // Newlines escaped twice on the way into the secret still work.
  const pem = key.includes("\\n") ? key.replaceAll("\\n", "\n") : key;
  if (!/-----BEGIN PRIVATE KEY-----[\s\S]+-----END PRIVATE KEY-----/.test(pem)) return null;
  return {
    clientEmail: email,
    privateKeyPem: pem,
    privateKeyId: typeof keyId === "string" && keyId !== "" ? keyId : null,
  };
}

const keys = new Map<string, Promise<CryptoKey>>();

function importPrivateKey(pem: string): Promise<CryptoKey> {
  let key = keys.get(pem);
  if (!key) {
    const der = base64Decode(pem.replace(/-----(BEGIN|END) PRIVATE KEY-----/g, ""));
    key = crypto.subtle.importKey(
      "pkcs8",
      der,
      { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" },
      false,
      ["sign"],
    );
    if (keys.size >= 4) keys.clear();
    keys.set(pem, key);
    key.catch(() => keys.delete(pem));
  }
  return key;
}

const encoder = new TextEncoder();
const segment = (value: unknown) => base64UrlEncode(encoder.encode(JSON.stringify(value)));

/** The signed JWT assertion for the token endpoint. */
export async function signAssertion(sa: ServiceAccount, nowMs: number): Promise<string> {
  const iat = Math.floor(nowMs / 1000);
  const header: Record<string, string> = { alg: "RS256", typ: "JWT" };
  if (sa.privateKeyId) header.kid = sa.privateKeyId;
  const claims = {
    iss: sa.clientEmail,
    scope: PLAY_SCOPE,
    aud: TOKEN_URL,
    iat,
    exp: iat + JWT_LIFETIME_S,
  };
  const input = `${segment(header)}.${segment(claims)}`;
  let key: CryptoKey;
  try {
    key = await importPrivateKey(sa.privateKeyPem);
  } catch {
    throw new GoogleAuthError("service account private key is not a usable PKCS#8 RSA key");
  }
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, encoder.encode(input));
  return `${input}.${base64UrlEncode(new Uint8Array(signature))}`;
}

/** A fresh in-memory token store (one per isolate in production). */
export function memoryTokenStore(): TokenStore {
  const entries = new Map<string, { token: string; expiresAt: number }>();
  return {
    get: (key) => entries.get(key),
    set: (key, value) => void entries.set(key, value),
    delete: (key) => void entries.delete(key),
    inflight: new Map(),
  };
}

const cacheKey = (sa: ServiceAccount) => `${sa.clientEmail}|${sa.privateKeyId ?? ""}`;

/** An OAuth error code is a short identifier (e.g. invalid_grant): safe to log. */
function oauthErrorCode(value: unknown): string {
  return typeof value === "string" && /^[a-z_]{1,40}$/.test(value) ? value : "unknown";
}

async function mint(
  sa: ServiceAccount,
  fetchFn: FetchFn,
  tokens: TokenStore,
  now: () => Date,
): Promise<string> {
  const assertion = await signAssertion(sa, now().getTime());
  let res: Response;
  try {
    res = await fetchWithTimeout(fetchFn, TOKEN_URL, {
      method: "POST",
      headers: {
        "content-type": "application/x-www-form-urlencoded",
        accept: "application/json",
      },
      body: new URLSearchParams({
        grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer",
        assertion,
      }).toString(),
    }, TOKEN_TIMEOUT_MS);
  } catch {
    throw new GoogleUnavailable("token endpoint unreachable");
  }
  let data: Record<string, unknown> = {};
  try {
    const parsed = await res.json();
    if (typeof parsed === "object" && parsed !== null) data = parsed as Record<string, unknown>;
  } catch {
    // Not JSON: handled by the status checks below.
  }
  if (res.status === 429 || res.status >= 500) {
    throw new GoogleUnavailable(`token endpoint answered ${res.status}`);
  }
  if (!res.ok) {
    throw new GoogleAuthError(
      `token endpoint answered ${res.status} ${oauthErrorCode(data.error)}`,
    );
  }
  const token = data.access_token;
  if (typeof token !== "string" || token === "") {
    throw new GoogleUnavailable("token endpoint returned no access_token");
  }
  const expiresIn = Number(data.expires_in);
  const ttlMs = (Number.isFinite(expiresIn) && expiresIn > 0 ? expiresIn : 3600) * 1000;
  tokens.set(cacheKey(sa), { token, expiresAt: now().getTime() + ttlMs });
  return token;
}

/**
 * An access token for [sa]: the cached one while it has more than 5 minutes
 * left, else a new one (concurrent callers share one token request).
 */
export function accessToken(
  sa: ServiceAccount,
  fetchFn: FetchFn,
  tokens: TokenStore,
  now: () => Date,
): Promise<string> {
  const key = cacheKey(sa);
  const cached = tokens.get(key);
  if (cached && cached.expiresAt - now().getTime() > REFRESH_MARGIN_MS) {
    return Promise.resolve(cached.token);
  }
  const pending = tokens.inflight.get(key);
  if (pending) return pending;
  const request = mint(sa, fetchFn, tokens, now).finally(() => tokens.inflight.delete(key));
  tokens.inflight.set(key, request);
  return request;
}

/** Drops [sa]'s cached token (after Google answered 401 to it). */
export function invalidateToken(sa: ServiceAccount, tokens: TokenStore): void {
  tokens.delete(cacheKey(sa));
}
