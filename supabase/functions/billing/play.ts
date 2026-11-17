/**
 * Google Play Developer API calls the billing functions make (REST v3):
 *   purchases.subscriptionsv2.get            GET  .../purchases/subscriptionsv2/tokens/{token}
 *   purchases.subscriptions.acknowledge      POST .../purchases/subscriptions/{productId}/tokens/{token}:acknowledge
 *   purchases.productsv2.getproductpurchasev2 GET .../purchases/productsv2/tokens/{token}
 *   purchases.products.consume               POST .../purchases/products/{productId}/tokens/{token}:consume
 * (consume also acknowledges a one-time purchase).
 */
import { accessToken, GoogleAuthError, invalidateToken } from "./google_auth.ts";
import type { ServiceAccount } from "./google_auth.ts";
import { errorName, fetchWithTimeout, SafeError } from "./http.ts";
import type { FetchFn, TokenStore } from "./types.ts";

export const PLAY_BASE = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications";
const PLAY_TIMEOUT_MS = 10_000;

/**
 * invalid:     Google doesn't know the token for this app/product (400/404/410).
 * permission:  the service account can't use the API (401/403, bad key).
 * unavailable: network error, timeout, 429 or 5xx: try again later.
 */
export type PlayErrorKind = "invalid" | "permission" | "unavailable";

export class PlayError extends SafeError {
  constructor(readonly kind: PlayErrorKind, readonly httpStatus: number | null, message: string) {
    super(message);
    this.name = "PlayError";
  }
}

type Json = Record<string, unknown>;

export interface PlayApi {
  getSubscription(token: string): Promise<Json>;
  getProduct(token: string): Promise<Json>;
  acknowledgeSubscription(productId: string, token: string): Promise<void>;
  consumeProduct(productId: string, token: string): Promise<void>;
}

interface PlayClientDeps {
  fetch: FetchFn;
  tokens: TokenStore;
  now(): Date;
}

/** Google's error `reason` / `status`, when it's a plain identifier (safe to log). */
async function googleReason(res: Response): Promise<string> {
  try {
    const body = await res.json() as {
      error?: { status?: unknown; errors?: { reason?: unknown }[] };
    };
    const value = body?.error?.errors?.[0]?.reason ?? body?.error?.status;
    return typeof value === "string" && /^[A-Za-z_]{1,64}$/.test(value) ? value : "";
  } catch {
    return "";
  }
}

export class PlayClient implements PlayApi {
  readonly #base: string;

  constructor(
    packageName: string,
    private readonly serviceAccount: ServiceAccount,
    private readonly deps: PlayClientDeps,
  ) {
    this.#base = `${PLAY_BASE}/${encodeURIComponent(packageName)}/purchases`;
  }

  getSubscription(token: string): Promise<Json> {
    return this.#call("GET", `${this.#base}/subscriptionsv2/tokens/${encodeURIComponent(token)}`);
  }

  getProduct(token: string): Promise<Json> {
    return this.#call("GET", `${this.#base}/productsv2/tokens/${encodeURIComponent(token)}`);
  }

  async acknowledgeSubscription(productId: string, token: string): Promise<void> {
    await this.#call(
      "POST",
      `${this.#base}/subscriptions/${encodeURIComponent(productId)}/tokens/${
        encodeURIComponent(token)
      }:acknowledge`,
      "{}",
    );
  }

  async consumeProduct(productId: string, token: string): Promise<void> {
    await this.#call(
      "POST",
      `${this.#base}/products/${encodeURIComponent(productId)}/tokens/${
        encodeURIComponent(token)
      }:consume`,
    );
  }

  async #call(method: string, url: string, body?: string, retried = false): Promise<Json> {
    let bearer: string;
    try {
      bearer = await accessToken(
        this.serviceAccount,
        this.deps.fetch,
        this.deps.tokens,
        this.deps.now,
      );
    } catch (e) {
      if (e instanceof GoogleAuthError) throw new PlayError("permission", null, e.message);
      throw new PlayError("unavailable", null, `no access token (${errorName(e)})`);
    }
    const headers: Record<string, string> = {
      authorization: `Bearer ${bearer}`,
      accept: "application/json",
    };
    if (body !== undefined) headers["content-type"] = "application/json";
    let res: Response;
    try {
      res = await fetchWithTimeout(
        this.deps.fetch,
        url,
        { method, headers, body },
        PLAY_TIMEOUT_MS,
      );
    } catch (e) {
      throw new PlayError("unavailable", null, `Play API unreachable (${errorName(e)})`);
    }

    // A token revoked early: get a new one and try once more.
    if (res.status === 401 && !retried) {
      await res.body?.cancel().catch(() => {});
      invalidateToken(this.serviceAccount, this.deps.tokens);
      return this.#call(method, url, body, true);
    }

    if (res.ok) {
      const text = await res.text().catch(() => "");
      if (text.trim() === "") return {};
      try {
        const parsed = JSON.parse(text);
        return typeof parsed === "object" && parsed !== null && !Array.isArray(parsed)
          ? parsed
          : {};
      } catch {
        throw new PlayError("unavailable", res.status, "Play API answered with non-JSON");
      }
    }

    const reason = await googleReason(res);
    const what = `Play API answered ${res.status}${reason ? ` ${reason}` : ""}`;
    if (res.status === 400 || res.status === 404 || res.status === 410) {
      throw new PlayError("invalid", res.status, what);
    }
    if (res.status === 401 || res.status === 403) {
      throw new PlayError("permission", res.status, what);
    }
    throw new PlayError("unavailable", res.status, what);
  }
}
