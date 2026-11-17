// Shared fakes for the billing / billing-rtdn *_test.ts files. Not deployed.
import { memoryTokenStore, TOKEN_URL } from "./google_auth.ts";
import { base64Decode } from "./http.ts";
import { handleRtdn } from "./rtdn.ts";
import type {
  BillingDeps,
  BillingStore,
  Entitlements,
  FetchFn,
  Kind,
  LogEntry,
  PurchaseRecord,
  PurchaseState,
  QuotaRow,
  StoredPurchase,
  UpsertResult,
} from "./types.ts";
import { handleBilling } from "./verify.ts";

export const PACKAGE = "com.travelino.travelino";
export const USER_ID = "11111111-2222-4333-8444-555555555555";
export const OTHER_USER_ID = "99999999-2222-4333-8444-555555555555";
export const GOOD_TOKEN = "good-user-token";
export const OTHER_TOKEN = "other-user-token";
/** verifyUser rejects (auth server down) for this token. */
export const BROKEN_TOKEN = "auth-down-token";
export const RTDN_SECRET = "rtdn-secret-0123456789abcdef";
export const SA_EMAIL = "play-api@test-project.iam.gserviceaccount.com";
export const SA_KEY_ID = "kid-0123";

type Json = Record<string, unknown>;
const DAY_MS = 86_400_000;

// ── service account key ───────────────────────────────────────────────────────

let keyPair: Promise<{ pem: string; publicKey: CryptoKey }> | null = null;

/** One RSA key pair per test process (generation is slow). */
export function testKey(): Promise<{ pem: string; publicKey: CryptoKey }> {
  keyPair ??= (async () => {
    const pair = await crypto.subtle.generateKey(
      {
        name: "RSASSA-PKCS1-v1_5",
        modulusLength: 2048,
        publicExponent: new Uint8Array([1, 0, 1]),
        hash: "SHA-256",
      },
      true,
      ["sign", "verify"],
    );
    const der = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
    let bin = "";
    for (const b of der) bin += String.fromCharCode(b);
    const lines = btoa(bin).match(/.{1,64}/g)!.join("\n");
    return {
      pem: `-----BEGIN PRIVATE KEY-----\n${lines}\n-----END PRIVATE KEY-----\n`,
      publicKey: pair.publicKey,
    };
  })();
  return keyPair;
}

/** A key file like the one Google Cloud downloads. */
export async function serviceAccountJson(overrides: Json = {}): Promise<string> {
  const { pem } = await testKey();
  return JSON.stringify({
    type: "service_account",
    project_id: "test-project",
    private_key_id: SA_KEY_ID,
    private_key: pem,
    client_email: SA_EMAIL,
    client_id: "1234567890",
    token_uri: TOKEN_URL,
    ...overrides,
  });
}

// ── Google resources ──────────────────────────────────────────────────────────

export interface SubscriptionOptions {
  state?: string;
  expiry?: Date | null;
  autoRenew?: boolean;
  productId?: string;
  basePlanId?: string;
  ack?: boolean;
  /** obfuscatedExternalAccountId; omitted when undefined. */
  accountId?: string;
  linked?: string;
  expiredToken?: string;
  test?: boolean;
}

/** A SubscriptionPurchaseV2 as purchases.subscriptionsv2.get returns it. */
export function subscriptionResource(o: SubscriptionOptions = {}): Json {
  const expiry = o.expiry === undefined ? new Date("2026-12-17T12:00:00Z") : o.expiry;
  return {
    kind: "androidpublisher#subscriptionPurchaseV2",
    regionCode: "IN",
    startTime: "2026-11-17T11:59:00Z",
    subscriptionState: o.state ?? "SUBSCRIPTION_STATE_ACTIVE",
    acknowledgementState: o.ack
      ? "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED"
      : "ACKNOWLEDGEMENT_STATE_PENDING",
    lineItems: [{
      productId: o.productId ?? "travelino_pro",
      ...(expiry ? { expiryTime: expiry.toISOString() } : {}),
      autoRenewingPlan: { autoRenewEnabled: o.autoRenew ?? true },
      offerDetails: { basePlanId: o.basePlanId ?? "monthly", offerTags: [] },
      latestSuccessfulOrderId: "GPA.3333-4137-0319-36762",
    }],
    ...(o.accountId !== undefined
      ? { externalAccountIdentifiers: { obfuscatedExternalAccountId: o.accountId } }
      : {}),
    ...(o.linked ? { linkedPurchaseToken: o.linked } : {}),
    ...(o.expiredToken
      ? { outOfAppPurchaseContext: { expiredPurchaseToken: o.expiredToken } }
      : {}),
    ...(o.test ? { testPurchase: {} } : {}),
  };
}

export interface ProductOptions {
  state?: "PURCHASED" | "PENDING" | "CANCELLED";
  productId?: string;
  quantity?: number;
  refundable?: number;
  consumed?: boolean;
  ack?: boolean;
  accountId?: string;
  test?: boolean;
}

/** A ProductPurchaseV2 as purchases.productsv2.getproductpurchasev2 returns it. */
export function productResource(o: ProductOptions = {}): Json {
  return {
    kind: "androidpublisher#productPurchaseV2",
    productLineItem: [{
      productId: o.productId ?? "trip_pass",
      productOfferDetails: {
        quantity: o.quantity ?? 1,
        ...(o.refundable !== undefined ? { refundableQuantity: o.refundable } : {}),
        consumptionState: o.consumed
          ? "CONSUMPTION_STATE_CONSUMED"
          : "CONSUMPTION_STATE_YET_TO_BE_CONSUMED",
        purchaseOptionId: "buy",
      },
    }],
    purchaseStateContext: { purchaseState: o.state ?? "PURCHASED" },
    orderId: "GPA.1234-5678-9012-34567",
    regionCode: "US",
    acknowledgementState: o.ack
      ? "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED"
      : "ACKNOWLEDGEMENT_STATE_PENDING",
    ...(o.accountId !== undefined ? { obfuscatedExternalAccountId: o.accountId } : {}),
    ...(o.test ? { testPurchaseContext: { fopType: "TEST" } } : {}),
  };
}

// ── fake Google (OAuth token endpoint + Play Developer API) ─────────────────────

const PLAY_ROUTES: [string, string, RegExp][] = [
  [
    "GET",
    "subscriptionsv2.get",
    /^\/androidpublisher\/v3\/applications\/([^/]+)\/purchases\/subscriptionsv2\/tokens\/([^/:]+)$/,
  ],
  [
    "POST",
    "subscriptions.acknowledge",
    /^\/androidpublisher\/v3\/applications\/([^/]+)\/purchases\/subscriptions\/([^/]+)\/tokens\/([^/:]+):acknowledge$/,
  ],
  [
    "GET",
    "productsv2.get",
    /^\/androidpublisher\/v3\/applications\/([^/]+)\/purchases\/productsv2\/tokens\/([^/:]+)$/,
  ],
  [
    "POST",
    "products.consume",
    /^\/androidpublisher\/v3\/applications\/([^/]+)\/purchases\/products\/([^/]+)\/tokens\/([^/:]+):consume$/,
  ],
];

export interface GoogleCall {
  method: string;
  url: URL;
  kind: string;
  auth: string | null;
  body: string | null;
}

function googleError(code: number, reason = "error"): Response {
  return new Response(
    JSON.stringify({
      error: { code, message: `fake ${code}`, status: "FAKE", errors: [{ reason }] },
    }),
    { status: code, headers: { "content-type": "application/json" } },
  );
}

/** In-memory Google: verifies the service account JWT, serves the four Play calls. */
export class FakeGoogle {
  subscriptions = new Map<string, Json>();
  products = new Map<string, Json>();
  calls: GoogleCall[] = [];
  /** Decoded JWT assertions received by the token endpoint. */
  assertions: { header: Json; claims: Json }[] = [];
  issued = new Map<string, number>();
  /** Per call kind ("token", "subscriptionsv2.get", ...): an HTTP status or "network". */
  fail = new Map<string, number | "network">();
  tokenTtl = 3599;
  #n = 0;

  constructor(private readonly publicKey: CryptoKey, private readonly clock: () => Date) {}

  count(kind: string): number {
    return this.calls.filter((c) => c.kind === kind).length;
  }

  fetch: FetchFn = async (input, init = {}) => {
    const url = new URL(input instanceof Request ? input.url : String(input));
    const method = init.method ?? "GET";
    const headers = new Headers(init.headers);
    const body = init.body == null ? null : String(init.body);
    let kind = url.href === TOKEN_URL ? "token" : "unknown";
    let match: RegExpExecArray | null = null;
    for (const [m, name, re] of PLAY_ROUTES) {
      const found = re.exec(url.pathname);
      if (found && m === method && url.hostname === "androidpublisher.googleapis.com") {
        kind = name;
        match = found;
      }
    }
    this.calls.push({ method, url, kind, auth: headers.get("authorization"), body });
    const failure = this.fail.get(kind);
    if (failure === "network") throw new TypeError("error sending request: connection refused");
    if (typeof failure === "number") return googleError(failure);
    if (kind === "token") return await this.#token(body ?? "");
    if (!match) return googleError(404, "notFound");

    const bearer = /^Bearer (.+)$/.exec(headers.get("authorization") ?? "")?.[1];
    const expiry = bearer ? this.issued.get(bearer) : undefined;
    if (!expiry || expiry <= this.clock().getTime()) return googleError(401, "authError");
    if (decodeURIComponent(match[1]) !== PACKAGE) return googleError(404, "applicationNotFound");
    const token = decodeURIComponent(match[match.length - 1]);

    switch (kind) {
      case "subscriptionsv2.get": {
        const sub = this.subscriptions.get(token);
        return sub ? Response.json(sub) : googleError(404, "purchaseTokenNotFound");
      }
      case "productsv2.get": {
        const product = this.products.get(token);
        return product ? Response.json(product) : googleError(404, "purchaseTokenNotFound");
      }
      case "subscriptions.acknowledge": {
        const sub = this.subscriptions.get(token);
        if (!sub) return googleError(404, "purchaseTokenNotFound");
        if (sub.acknowledgementState === "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED") {
          return googleError(400, "invalidPurchaseState");
        }
        sub.acknowledgementState = "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED";
        return new Response(null, { status: 200 });
      }
      case "products.consume": {
        const product = this.products.get(token);
        if (!product) return googleError(404, "purchaseTokenNotFound");
        for (const item of product.productLineItem as Json[]) {
          (item.productOfferDetails as Json).consumptionState = "CONSUMPTION_STATE_CONSUMED";
        }
        product.acknowledgementState = "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED";
        return new Response(null, { status: 200 });
      }
    }
    return googleError(404, "notFound");
  };

  async #token(body: string): Promise<Response> {
    const form = new URLSearchParams(body);
    const invalid = (why: string) =>
      Response.json({ error: "invalid_grant", error_description: why }, { status: 400 });
    if (form.get("grant_type") !== "urn:ietf:params:oauth:grant-type:jwt-bearer") {
      return invalid("grant_type");
    }
    const parts = (form.get("assertion") ?? "").split(".");
    if (parts.length !== 3) return invalid("not a JWT");
    const decode = (s: string) => JSON.parse(new TextDecoder().decode(base64Decode(s)));
    const header = decode(parts[0]);
    const claims = decode(parts[1]);
    const signed = await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      this.publicKey,
      base64Decode(parts[2]),
      new TextEncoder().encode(`${parts[0]}.${parts[1]}`),
    );
    if (!signed) return invalid("bad signature");
    this.assertions.push({ header, claims });
    const now = Math.floor(this.clock().getTime() / 1000);
    if (header.alg !== "RS256" || header.typ !== "JWT") return invalid("header");
    if (claims.aud !== TOKEN_URL || claims.iss !== SA_EMAIL) return invalid("aud/iss");
    if (claims.scope !== "https://www.googleapis.com/auth/androidpublisher") {
      return invalid("scope");
    }
    if (claims.exp - claims.iat > 3600 || Math.abs(claims.iat - now) > 60) return invalid("time");
    const token = `ya29.fake-${++this.#n}`;
    this.issued.set(token, this.clock().getTime() + this.tokenTtl * 1000);
    return Response.json({ access_token: token, expires_in: this.tokenTtl, token_type: "Bearer" });
  }
}

// ── fake store: in-memory twin of the 036 billing RPCs ─────────────────────────

interface Row {
  userId: string;
  productId: string;
  kind: Kind;
  state: PurchaseState;
  basePlanId: string | null;
  expiresAt: string | null;
  autoRenewing: boolean;
  acknowledged: boolean;
  consumed: boolean;
  orderId: string | null;
  linked: string | null;
  quantity: number;
  unitDays: number | null;
  grantedAt: number | null;
  checkedAt: number;
  updatedAt: number;
  raw: Json;
}

export class FakeStore implements BillingStore {
  rows = new Map<string, Row>();
  profiles = new Set<string>([USER_ID, OTHER_USER_ID]);
  promos: { userId: string; expiresAt: Date }[] = [];
  verifyLimit = 60;
  verifyUsed = new Map<string, number>();
  tripPassDays = 7;
  graceHours = 24;
  failure: Error | null = null;
  calls: string[] = [];
  /** Twin of play_pass_history (keyed by token here; SHA-256 of it in SQL). */
  passHistory = new Map<
    string,
    { grantedAt: number | null; unitDays: number | null; voided: boolean }
  >();
  #seq = 0;

  constructor(private readonly clock: () => Date) {}

  #enter(name: string) {
    this.calls.push(name);
    if (this.failure) throw this.failure;
  }

  #stored(row: Row): StoredPurchase {
    return {
      userId: row.userId,
      productId: row.productId,
      kind: row.kind,
      state: row.state,
      expiresAt: row.expiresAt,
      acknowledged: row.acknowledged,
      consumed: row.consumed,
      granted: row.grantedAt !== null,
      quantity: row.quantity,
      checkedAt: new Date(row.checkedAt).toISOString(),
    };
  }

  getPurchase(token: string): Promise<StoredPurchase | null> {
    this.#enter("getPurchase");
    const row = this.rows.get(token);
    return Promise.resolve(row ? this.#stored(row) : null);
  }

  upsertPurchase(userId: string, r: PurchaseRecord, checkedAt: Date): Promise<UpsertResult> {
    this.#enter("upsertPurchase");
    const now = this.clock().getTime();
    const checked = Math.min(checkedAt.getTime(), now);
    const quantity = Math.max(r.quantity, 0);
    const state: PurchaseState = r.kind === "one_time" && quantity === 0 ? "refunded" : r.state;
    const result = (row: Row | null, outcome: UpsertResult["outcome"], newlyGranted = false) =>
      Promise.resolve({
        outcome,
        state: row?.state ?? null,
        expiresAt: row?.expiresAt ?? null,
        acknowledged: row?.acknowledged ?? false,
        consumed: row?.consumed ?? false,
        newlyGranted,
      });
    let row = this.rows.get(r.purchaseToken);
    if (!row) {
      if (!this.profiles.has(userId)) return result(null, "no_account");
      row = {
        userId,
        productId: r.productId,
        kind: r.kind,
        state,
        basePlanId: r.basePlanId,
        expiresAt: r.kind === "subscription" ? r.expiresAt : null,
        autoRenewing: r.kind === "subscription" && r.autoRenewing,
        acknowledged: r.acknowledged,
        consumed: r.consumed,
        orderId: r.orderId,
        linked: r.linkedPurchaseToken,
        quantity: r.kind === "one_time" ? quantity : 1,
        unitDays: null,
        grantedAt: null,
        checkedAt: checked,
        updatedAt: now + ++this.#seq,
        raw: r.raw,
      };
      this.rows.set(r.purchaseToken, row);
    } else {
      if (row.userId !== userId) return result(null, "other_account");
      if (row.kind !== r.kind || row.productId !== r.productId) return result(row, "mismatch");
      if (row.checkedAt > checked) return result(row, "stale");
      // A refunded one-time purchase stays refunded; a subscription follows Google.
      row.state = row.kind === "one_time" && row.state === "refunded" ? "refunded" : state;
      row.basePlanId = r.basePlanId ?? row.basePlanId;
      if (row.kind === "subscription") row.expiresAt = r.expiresAt;
      row.autoRenewing = row.kind === "subscription" && r.autoRenewing;
      row.acknowledged ||= r.acknowledged;
      row.consumed ||= r.consumed;
      row.orderId = r.orderId ?? row.orderId;
      row.linked = r.linkedPurchaseToken ?? row.linked;
      if (row.kind === "one_time") row.quantity = Math.min(quantity, row.quantity);
      row.raw = r.raw;
      row.checkedAt = checked;
      row.updatedAt = now + ++this.#seq;
    }
    let newly = false;
    if (row.kind === "one_time") {
      const history = this.passHistory.get(r.purchaseToken) ??
        { grantedAt: null, unitDays: null, voided: false };
      this.passHistory.set(r.purchaseToken, history);
      if (history.voided) row.state = "refunded";
      if (row.grantedAt === null && history.grantedAt !== null) {
        row.grantedAt = history.grantedAt;
        row.unitDays = history.unitDays;
      } else if (row.state === "active" && row.grantedAt === null && row.quantity > 0) {
        row.grantedAt = checked;
        row.unitDays = this.tripPassDays;
        history.grantedAt = checked;
        history.unitDays = this.tripPassDays;
        newly = true;
      }
      this.#rechain(row.userId);
    }
    return result(row, "recorded", newly);
  }

  #rechain(userId: string) {
    const passes = [...this.rows.entries()]
      .filter(([, p]) =>
        p.userId === userId && p.kind === "one_time" && p.state === "active" &&
        p.grantedAt !== null && p.unitDays !== null && p.quantity > 0
      )
      .sort(([ta, a], [tb, b]) => a.grantedAt! - b.grantedAt! || (ta < tb ? -1 : 1));
    let end: number | null = null;
    for (const [, p] of passes) {
      const start: number = Math.max(end ?? p.grantedAt!, p.grantedAt!);
      end = start + p.unitDays! * p.quantity * DAY_MS;
      p.expiresAt = new Date(end).toISOString();
    }
  }

  setFlags(token: string, flags: { acknowledged?: boolean; consumed?: boolean }): Promise<void> {
    this.#enter("setFlags");
    const row = this.rows.get(token);
    if (row) {
      row.acknowledged ||= flags.acknowledged === true;
      row.consumed ||= flags.consumed === true;
    }
    return Promise.resolve();
  }

  markRefunded(
    token: string,
    remaining?: number | null,
  ): Promise<"refunded" | "partial" | "unchanged" | "not_found"> {
    this.#enter("markRefunded");
    const row = this.rows.get(token);
    if (!row) return Promise.resolve("not_found");
    let outcome: "refunded" | "partial" | "unchanged";
    if (row.kind === "one_time" && row.state !== "refunded" && remaining != null) {
      if (remaining >= row.quantity) outcome = "unchanged";
      else if (remaining >= 1) {
        row.quantity = remaining;
        outcome = "partial";
      } else outcome = "refunded";
    } else outcome = "refunded";
    if (outcome === "refunded") {
      row.state = "refunded";
      row.autoRenewing = false;
      if (row.kind === "one_time") {
        const history = this.passHistory.get(token) ??
          { grantedAt: null, unitDays: null, voided: false };
        history.voided = true;
        this.passHistory.set(token, history);
      }
    }
    if (row.kind === "one_time") this.#rechain(row.userId);
    return Promise.resolve(outcome);
  }

  async noteVoided(token: string): Promise<"refunded" | "noted"> {
    this.#enter("noteVoided");
    if (this.rows.has(token)) {
      await this.markRefunded(token);
      return "refunded";
    }
    const history = this.passHistory.get(token) ??
      { grantedAt: null, unitDays: null, voided: false };
    history.voided = true;
    this.passHistory.set(token, history);
    return "noted";
  }

  /** Test helper: what delete_user's cascade does to this user's purchases. */
  deleteAccount(userId: string): void {
    for (const [token, row] of this.rows) if (row.userId === userId) this.rows.delete(token);
    this.profiles.delete(userId);
  }

  markReplaced(token: string): Promise<boolean> {
    this.#enter("markReplaced");
    const row = this.rows.get(token);
    if (
      !row || row.kind !== "subscription" || row.state === "expired" || row.state === "refunded"
    ) {
      return Promise.resolve(false);
    }
    const now = this.clock().getTime();
    row.state = "expired";
    row.autoRenewing = false;
    row.expiresAt = new Date(Math.min(row.expiresAt ? Date.parse(row.expiresAt) : now, now))
      .toISOString();
    return Promise.resolve(true);
  }

  entitlements(userId: string): Promise<Entitlements> {
    this.#enter("entitlements");
    const now = this.clock().getTime();
    const ms = (iso: string | null) => (iso ? Date.parse(iso) : NaN);
    const active: { source: Entitlements["source"]; row: Row | null; expiresAt: number }[] = [];
    for (const row of this.rows.values()) {
      if (row.userId !== userId) continue;
      const end = ms(row.expiresAt);
      if (row.kind === "subscription") {
        const inForce = ["active", "grace", "canceled"].includes(row.state) && end > now;
        const renewing = ["active", "grace"].includes(row.state) && row.autoRenewing &&
          end + this.graceHours * 3_600_000 > now;
        if (inForce || renewing) active.push({ source: "subscription", row, expiresAt: end });
      } else if (
        row.state === "active" && row.grantedAt !== null && row.quantity > 0 && end > now
      ) {
        active.push({ source: "trip_pass", row, expiresAt: end });
      }
    }
    for (const p of this.promos) {
      if (p.userId === userId && p.expiresAt.getTime() > now) {
        active.push({ source: "promo", row: null, expiresAt: p.expiresAt.getTime() });
      }
    }
    active.sort((a, b) =>
      Number(b.source === "subscription" && b.row!.autoRenewing) -
        Number(a.source === "subscription" && a.row!.autoRenewing) || b.expiresAt - a.expiresAt
    );
    const best = active[0];
    const subs = [...this.rows.values()].filter((r) =>
      r.userId === userId && r.kind === "subscription"
    )
      .sort((a, b) => {
        const ea = Number(
          ["active", "grace", "canceled"].includes(a.state) && ms(a.expiresAt) > now,
        );
        const eb = Number(
          ["active", "grace", "canceled"].includes(b.state) && ms(b.expiresAt) > now,
        );
        const la = Number(!["expired", "refunded"].includes(a.state));
        const lb = Number(!["expired", "refunded"].includes(b.state));
        return eb - ea || lb - la || b.updatedAt - a.updatedAt;
      });
    return Promise.resolve({
      is_pro: best !== undefined,
      source: best?.source ?? null,
      expires_at: best ? new Date(best.expiresAt).toISOString() : null,
      auto_renewing: best
        ? (best.row?.kind === "subscription" ? best.row.autoRenewing : false)
        : null,
      product_id: best?.row?.productId ?? null,
      base_plan_id: best?.row?.basePlanId ?? null,
      subscription_state: subs[0]?.state ?? null,
    });
  }

  chargeVerify(userId: string): Promise<QuotaRow> {
    this.#enter("chargeVerify");
    const used = this.verifyUsed.get(userId) ?? 0;
    if (used + 1 > this.verifyLimit) {
      return Promise.resolve({
        allowed: false,
        scope: "user",
        resets_at: "2026-11-18T00:00:00+00:00",
      });
    }
    this.verifyUsed.set(userId, used + 1);
    return Promise.resolve({ allowed: true, scope: null });
  }

  /** Test helper: the stored row. */
  row(token: string): Row | undefined {
    return this.rows.get(token);
  }
}

// ── harness ─────────────────────────────────────────────────────────────────────

export interface Harness {
  deps: BillingDeps;
  google: FakeGoogle;
  store: FakeStore;
  logs: LogEntry[];
  clock: { now: Date };
  env: Record<string, string | undefined>;
  /** POST /verify as the test user (or [token]; null = no header). */
  verify(
    body: unknown,
    opts?: { token?: string | null; path?: string; method?: string },
  ): Promise<Response>;
  /** A Pub/Sub push of [notification] (wrapped like Pub/Sub unless wrap is false). */
  rtdn(
    notification: unknown,
    opts?: { secret?: string | null; wrap?: boolean; body?: string; method?: string },
  ): Promise<Response>;
  advance(ms: number): void;
}

export async function harness(
  opts: { env?: Record<string, string | undefined>; now?: Date } = {},
): Promise<Harness> {
  const { publicKey } = await testKey();
  const clock = { now: opts.now ?? new Date("2026-11-17T12:00:00Z") };
  const google = new FakeGoogle(publicKey, () => clock.now);
  const store = new FakeStore(() => clock.now);
  const logs: LogEntry[] = [];
  const env: Record<string, string | undefined> = {
    ANDROID_PACKAGE_NAME: PACKAGE,
    GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: await serviceAccountJson(),
    PLAY_RTDN_TOKEN: RTDN_SECRET,
    ...opts.env,
  };
  const deps: BillingDeps = {
    fetch: google.fetch,
    verifyUser(token) {
      if (token === BROKEN_TOKEN) return Promise.reject(new Error("auth down"));
      if (token === GOOD_TOKEN) return Promise.resolve(USER_ID);
      if (token === OTHER_TOKEN) return Promise.resolve(OTHER_USER_ID);
      return Promise.resolve(null);
    },
    store,
    env: { get: (name) => env[name] },
    now: () => clock.now,
    tokens: memoryTokenStore(),
    log: (entry) => logs.push(entry),
  };
  return {
    deps,
    google,
    store,
    logs,
    clock,
    env,
    verify(body, { token = GOOD_TOKEN, path = "/verify", method = "POST" } = {}) {
      const headers = new Headers({ "content-type": "application/json", apikey: "anon-key" });
      if (token !== null) headers.set("authorization", `Bearer ${token}`);
      return handleBilling(
        new Request(`http://localhost/billing${path}`, {
          method,
          headers,
          body: method === "GET"
            ? undefined
            : typeof body === "string"
            ? body
            : JSON.stringify(body),
        }),
        deps,
      );
    },
    rtdn(notification, { secret = RTDN_SECRET, wrap = true, body, method = "POST" } = {}) {
      const payload = body ?? JSON.stringify(
        wrap
          ? {
            message: {
              attributes: {},
              data: btoa(JSON.stringify(notification)),
              messageId: "136969346945",
              publishTime: "2026-11-17T12:00:00Z",
            },
            subscription: "projects/test-project/subscriptions/play-rtdn",
          }
          : notification,
      );
      const query = secret === null ? "" : `?token=${encodeURIComponent(secret)}`;
      return handleRtdn(
        new Request(`http://localhost/billing-rtdn${query}`, {
          method,
          headers: { "content-type": "application/json" },
          body: method === "GET" ? undefined : payload,
        }),
        deps,
      );
    },
    advance(ms) {
      clock.now = new Date(clock.now.getTime() + ms);
    },
  };
}

// ── notifications ───────────────────────────────────────────────────────────────

export const subscriptionNotification = (token: string, type: number, pkg = PACKAGE) => ({
  version: "1.0",
  packageName: pkg,
  eventTimeMillis: "1763380800000",
  subscriptionNotification: { version: "1.0", notificationType: type, purchaseToken: token },
});

export const oneTimeNotification = (token: string, type: number) => ({
  version: "1.0",
  packageName: PACKAGE,
  eventTimeMillis: "1763380800000",
  oneTimeProductNotification: {
    version: "1.0",
    notificationType: type,
    purchaseToken: token,
    sku: "trip_pass",
  },
});

export const voidedNotification = (token: string, productType: number, refundType = 1) => ({
  version: "1.0",
  packageName: PACKAGE,
  eventTimeMillis: "1763380800000",
  voidedPurchaseNotification: {
    purchaseToken: token,
    orderId: "GPA.1234",
    productType,
    refundType,
  },
});

export const testNotification = () => ({
  version: "1.0",
  packageName: PACKAGE,
  eventTimeMillis: "1763380800000",
  testNotification: { version: "1.0" },
});

/** The `error` object of an error response. */
export async function errorBody(res: Response): Promise<Json> {
  return (await res.json()).error as Json;
}
