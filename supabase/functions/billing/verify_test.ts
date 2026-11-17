import { assert, assertEquals, assertFalse } from "@std/assert";
import { accountHash } from "./purchase.ts";
import {
  BROKEN_TOKEN,
  errorBody,
  GOOD_TOKEN,
  harness,
  OTHER_TOKEN,
  OTHER_USER_ID,
  productResource,
  SA_EMAIL,
  SA_KEY_ID,
  subscriptionResource,
  USER_ID,
} from "./testing.ts";
import { FRESH_MS } from "./verify.ts";

const SUB = "sub-token.AO-J1Oz_0001";
const PASS = "pass-token.AO-J1Oz_0001";
const subBody = (token = SUB) => ({
  product_id: "travelino_pro",
  purchase_token: token,
  kind: "subscription",
});
const passBody = (token = PASS) => ({
  product_id: "trip_pass",
  purchase_token: token,
  kind: "one_time",
});
const DAY = 86_400_000;

// ── auth and routing ─────────────────────────────────────────────────────────

Deno.test("verify: no / invalid token -> 401; auth server down -> 502; nothing called", async () => {
  const h = await harness();
  for (const token of [null, "not-a-user"]) {
    const res = await h.verify(subBody(), { token });
    assertEquals(res.status, 401);
    const err = await errorBody(res);
    assertEquals(err.reason, "unauthenticated");
    assertEquals(err.status, "UNAUTHENTICATED");
  }
  const down = await h.verify(subBody(), { token: BROKEN_TOKEN });
  assertEquals(down.status, 502);
  assertEquals((await errorBody(down)).reason, "upstream_error");
  assertEquals(h.google.calls.length, 0);
  assertEquals(h.store.calls.length, 0);
});

Deno.test("verify: unknown route or method -> 404; hosted and bare paths both route", async () => {
  const h = await harness();
  for (
    const [path, method] of [["/nope", "POST"], ["/verify", "GET"], ["/health", "POST"], [
      "/",
      "GET",
    ]]
  ) {
    const res = await h.verify(subBody(), { path, method });
    assertEquals(res.status, 404, `${method} ${path}`);
    assertEquals((await errorBody(res)).reason, "not_found");
  }
  h.google.subscriptions.set(SUB, subscriptionResource());
  const { handleBilling } = await import("./verify.ts");
  for (
    const url of [
      "http://x/functions/v1/billing/verify",
      "http://x/verify",
      "http://x/billing/verify/",
    ]
  ) {
    const res = await handleBilling(
      new Request(url, {
        method: "POST",
        headers: { authorization: `Bearer ${GOOD_TOKEN}` },
        body: JSON.stringify(subBody()),
      }),
      h.deps,
    );
    assertEquals(res.status, 200, url);
    await res.body?.cancel();
  }
});

Deno.test("verify: missing configuration -> 503 not_configured before anything is read", async () => {
  for (
    const env of [
      { ANDROID_PACKAGE_NAME: undefined },
      { ANDROID_PACKAGE_NAME: "not a package" },
      { GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: undefined },
      { GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: '{"type":"service_account"}' },
      { PLAY_PRODUCT_IDS: "travelino_pro=subscription" },
    ]
  ) {
    const h = await harness({ env });
    const res = await h.verify(subBody());
    assertEquals(res.status, 503, JSON.stringify(env));
    assertEquals((await errorBody(res)).reason, "not_configured");
    assertEquals(h.google.calls.length + h.store.calls.length, 0);
  }
});

Deno.test("verify: malformed requests -> 400 bad_request (413 when too large), nothing called", async () => {
  const h = await harness();
  const bad: unknown[] = [
    "not json",
    "[]",
    {},
    { ...subBody(), product_id: "Travelino Pro" },
    { ...subBody(), purchase_token: "has space" },
    { ...subBody(), purchase_token: "" },
    { ...subBody(), purchase_token: "x".repeat(2049) },
    { ...subBody(), kind: "consumable" },
    { ...subBody(), product_id: "gold_coins" },
    { ...subBody(), kind: "one_time" },
    { ...passBody(), kind: "subscription" },
  ];
  for (const body of bad) {
    const res = await h.verify(body);
    assertEquals(res.status, 400, JSON.stringify(body).slice(0, 80));
    assertEquals((await errorBody(res)).reason, "bad_request");
  }
  const big = await h.verify({ ...subBody(), pad: "x".repeat(17 * 1024) });
  assertEquals(big.status, 413);
  assertEquals((await errorBody(big)).reason, "too_large");
  assertEquals(h.google.calls.length, 0);
  assertFalse(h.store.calls.includes("upsertPurchase"));
});

// ── subscriptions ──────────────────────────────────────────────────────────────

Deno.test("verify subscription: checks Google with a service-account token, records, acknowledges, answers my_entitlements", async () => {
  const h = await harness();
  const expiry = new Date(h.clock.now.getTime() + 30 * DAY);
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ expiry, accountId: await accountHash(USER_ID) }),
  );
  const res = await h.verify(subBody());
  assertEquals(res.status, 200);
  assertEquals(res.headers.get("cache-control"), "no-store");
  const json = await res.json();
  assertEquals(json, {
    is_pro: true,
    source: "subscription",
    expires_at: expiry.toISOString(),
    auto_renewing: true,
    product_id: "travelino_pro",
    base_plan_id: "monthly",
    subscription_state: "active",
    purchase: {
      product_id: "travelino_pro",
      kind: "subscription",
      state: "active",
      expires_at: expiry.toISOString(),
      acknowledged: true,
      consumed: false,
    },
  });

  // OAuth: one RS256 JWT for the service account, scope androidpublisher.
  assertEquals(h.google.count("token"), 1);
  const { header, claims } = h.google.assertions[0];
  assertEquals(header, { alg: "RS256", typ: "JWT", kid: SA_KEY_ID });
  assertEquals(claims.iss, SA_EMAIL);
  assertEquals(claims.scope, "https://www.googleapis.com/auth/androidpublisher");
  assertEquals(claims.aud, "https://oauth2.googleapis.com/token");
  assertEquals((claims.exp as number) - (claims.iat as number), 3600);

  const get = h.google.calls.find((c) => c.kind === "subscriptionsv2.get")!;
  assertEquals(
    get.url.toString(),
    `https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.travelino.travelino/purchases/subscriptionsv2/tokens/${SUB}`,
  );
  assert(get.auth?.startsWith("Bearer ya29.fake-"));
  const ack = h.google.calls.find((c) => c.kind === "subscriptions.acknowledge")!;
  assertEquals(
    ack.url.pathname,
    `/androidpublisher/v3/applications/com.travelino.travelino/purchases/subscriptions/travelino_pro/tokens/${SUB}:acknowledge`,
  );
  assertEquals(ack.method, "POST");
  assertEquals(h.store.row(SUB)!.acknowledged, true);
  assertEquals(h.store.row(SUB)!.userId, USER_ID);
  assertEquals(h.store.verifyUsed.get(USER_ID), 1, "one billing_verify unit");
});

Deno.test("verify subscription: a retry is idempotent and served from the ledger while fresh", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource({ accountId: await accountHash(USER_ID) }));
  assertEquals((await h.verify(subBody())).status, 200);
  const calls = h.google.calls.length;
  const again = await h.verify(subBody());
  assertEquals(again.status, 200);
  assertEquals((await again.json()).is_pro, true);
  assertEquals(h.google.calls.length, calls, "no Google call within the freshness window");
  assertEquals(h.store.verifyUsed.get(USER_ID), 1, "no quota charged for a cached answer");
  assertEquals(h.logs.at(-1)!.outcome, "cached");

  // Past the window: read again (one Play call, token reused), no second acknowledge.
  h.advance(FRESH_MS + 1);
  assertEquals((await h.verify(subBody())).status, 200);
  assertEquals(h.google.count("subscriptionsv2.get"), 2);
  assertEquals(h.google.count("subscriptions.acknowledge"), 1);
  assertEquals(h.google.count("token"), 1, "OAuth token cached in memory");
});

Deno.test("verify: the OAuth token is refreshed near expiry, and once on a 401", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource({ accountId: await accountHash(USER_ID) }));
  h.google.subscriptions.set(
    "sub-2",
    subscriptionResource({ accountId: await accountHash(USER_ID) }),
  );
  assertEquals((await h.verify(subBody())).status, 200);
  h.advance(56 * 60_000); // < 5 min left on the 3599 s token
  assertEquals((await h.verify(subBody("sub-2"))).status, 200);
  assertEquals(h.google.count("token"), 2);

  // Google revokes the cached token: one retry with a fresh one.
  h.google.issued.clear();
  h.advance(FRESH_MS + 1);
  const res = await h.verify(subBody());
  assertEquals(res.status, 200);
  await res.body?.cancel();
  assertEquals(h.google.count("token"), 3);
});

Deno.test("verify: replaying another account's token -> 409 other_account without asking Google", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource());
  assertEquals((await h.verify(subBody())).status, 200);
  const calls = h.google.calls.length;
  const res = await h.verify(subBody(), { token: OTHER_TOKEN });
  assertEquals(res.status, 409);
  const err = await errorBody(res);
  assertEquals(err.reason, "other_account");
  assertEquals(err.status, "ALREADY_EXISTS");
  assertEquals(h.google.calls.length, calls);
  assertEquals((await h.store.entitlements(OTHER_USER_ID)).is_pro, false);
  assertEquals(h.store.row(SUB)!.userId, USER_ID);
});

Deno.test("verify: a purchase tagged for another account (obfuscatedExternalAccountId) -> 409, not recorded or acknowledged", async () => {
  const h = await harness();
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ accountId: await accountHash(OTHER_USER_ID) }),
  );
  const res = await h.verify(subBody());
  assertEquals(res.status, 409);
  assertEquals((await errorBody(res)).reason, "other_account");
  assertEquals(h.store.row(SUB), undefined);
  assertEquals(h.google.count("subscriptions.acknowledge"), 0);
  assertEquals(h.logs.at(-1)!.outcome, "account_mismatch");
  // The account it was bought for can claim it.
  assertEquals((await h.verify(subBody(), { token: OTHER_TOKEN })).status, 200);
});

Deno.test("verify: a purchase made outside the app (no obfuscated id) goes to the first account that verifies it", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource());
  assertEquals((await h.verify(subBody(), { token: OTHER_TOKEN })).status, 200);
  assertEquals(h.store.row(SUB)!.userId, OTHER_USER_ID);
  assertEquals((await h.verify(subBody())).status, 409);
});

Deno.test("verify: the account hash is lower-case hex SHA-256 of the user id text", async () => {
  // printf '%s' 11111111-2222-4333-8444-555555555555 | shasum -a 256
  assertEquals(
    await accountHash(USER_ID),
    "cf4c4732fd3b8f8a55b60871950a2f22c893ea7afd75d2146826534e3f67cc49",
  );
  assertEquals(await accountHash(USER_ID.toUpperCase()), await accountHash(USER_ID));
});

Deno.test("verify: Google's answers map to client errors / retryable errors; nothing is recorded", async () => {
  const cases: [string, number | "network", number, string][] = [
    ["subscriptionsv2.get", 404, 400, "invalid_purchase"],
    ["subscriptionsv2.get", 410, 400, "invalid_purchase"],
    ["subscriptionsv2.get", 400, 400, "invalid_purchase"],
    ["subscriptionsv2.get", 403, 503, "not_configured"],
    ["subscriptionsv2.get", 500, 502, "upstream_error"],
    ["subscriptionsv2.get", 429, 502, "upstream_error"],
    ["subscriptionsv2.get", "network", 502, "upstream_error"],
    ["token", 400, 503, "not_configured"],
    ["token", 503, 502, "upstream_error"],
    ["token", "network", 502, "upstream_error"],
  ];
  for (const [kind, failure, status, reason] of cases) {
    const h = await harness();
    h.google.subscriptions.set(SUB, subscriptionResource());
    h.google.fail.set(kind, failure);
    const res = await h.verify(subBody());
    assertEquals(res.status, status, `${kind} ${failure}`);
    assertEquals((await errorBody(res)).reason, reason, `${kind} ${failure}`);
    assertEquals(h.store.row(SUB), undefined);
  }
  // A token Google doesn't know at all.
  const h = await harness();
  const res = await h.verify(subBody("never-sold"));
  assertEquals(res.status, 400);
  assertEquals((await errorBody(res)).message, "Google Play doesn't recognise this purchase.");
});

Deno.test("verify: a purchase that isn't one of our products -> 400 invalid_purchase", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource({ productId: "someone_elses_sub" }));
  const res = await h.verify(subBody());
  assertEquals(res.status, 400);
  assertEquals((await errorBody(res)).reason, "invalid_purchase");
  // Products are config: PLAY_PRODUCT_IDS can add one.
  const h2 = await harness({
    env: {
      PLAY_PRODUCT_IDS: "travelino_pro:subscription,pro_family:subscription,trip_pass:trip_pass",
    },
  });
  h2.google.subscriptions.set(SUB, subscriptionResource({ productId: "pro_family" }));
  const res2 = await h2.verify({ ...subBody(), product_id: "pro_family" });
  assertEquals(res2.status, 200);
  assertEquals((await res2.json()).product_id, "pro_family");
});

Deno.test("verify subscription: pending payment -> recorded, not Pro, not acknowledged", async () => {
  const h = await harness();
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ state: "SUBSCRIPTION_STATE_PENDING", expiry: null }),
  );
  const res = await h.verify(subBody());
  assertEquals(res.status, 200);
  const json = await res.json();
  assertEquals(json.is_pro, false);
  assertEquals(json.purchase.state, "pending");
  assertEquals(json.purchase.acknowledged, false);
  assertEquals(h.google.count("subscriptions.acknowledge"), 0);
  // Pending purchases are always re-read (never cached).
  assertEquals((await h.verify(subBody())).status, 200);
  assertEquals(h.google.count("subscriptionsv2.get"), 2);
});

Deno.test("verify subscription: an acknowledge Google refuses still answers 200 and is retried next time", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource());
  h.google.fail.set("subscriptions.acknowledge", 503);
  const res = await h.verify(subBody());
  assertEquals(res.status, 200);
  const json = await res.json();
  assertEquals(json.is_pro, true);
  assertEquals(json.purchase.acknowledged, false);
  h.google.fail.delete("subscriptions.acknowledge");
  // Not settled (owes an acknowledgement): read again even inside the window.
  const again = await h.verify(subBody());
  assertEquals((await again.json()).purchase.acknowledged, true);
  assertEquals(h.google.count("subscriptions.acknowledge"), 2);
});

Deno.test("verify subscription: an upgrade's linkedPurchaseToken ends the old subscription", async () => {
  const h = await harness();
  h.google.subscriptions.set("old-sub", subscriptionResource({ basePlanId: "monthly" }));
  assertEquals((await h.verify(subBody("old-sub"))).status, 200);
  h.google.subscriptions.set(
    "new-sub",
    subscriptionResource({
      basePlanId: "yearly",
      linked: "old-sub",
      expiry: new Date(Date.UTC(2027, 10, 17)),
    }),
  );
  const res = await h.verify(subBody("new-sub"));
  const json = await res.json();
  assertEquals(json.base_plan_id, "yearly");
  assertEquals(h.store.row("old-sub")!.state, "expired");
  assertEquals(h.store.calls.filter((c) => c === "markReplaced").length, 1);
});

Deno.test("verify subscription: license-tester purchases work and are marked test in the ledger", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource({ test: true }));
  assertEquals((await h.verify(subBody())).status, 200);
  assertEquals(h.store.row(SUB)!.raw.test, true);
});

// ── Trip Pass ──────────────────────────────────────────────────────────────────

Deno.test("verify Trip Pass: grants 7 days, consumes it server-side, extends on a second pass", async () => {
  const h = await harness();
  const hash = await accountHash(USER_ID);
  h.google.products.set(PASS, productResource({ accountId: hash }));
  const res = await h.verify(passBody());
  assertEquals(res.status, 200);
  const json = await res.json();
  const end1 = new Date(h.clock.now.getTime() + 7 * DAY).toISOString();
  assertEquals(json.is_pro, true);
  assertEquals(json.source, "trip_pass");
  assertEquals(json.expires_at, end1);
  assertEquals(json.auto_renewing, false);
  assertEquals(json.purchase, {
    product_id: "trip_pass",
    kind: "one_time",
    state: "active",
    expires_at: end1,
    acknowledged: true,
    consumed: true,
  });
  const consume = h.google.calls.find((c) => c.kind === "products.consume")!;
  assertEquals(
    consume.url.pathname,
    `/androidpublisher/v3/applications/com.travelino.travelino/purchases/products/trip_pass/tokens/${PASS}:consume`,
  );
  assertEquals(consume.body, null, "consume sends an empty body");
  assertEquals(
    h.google.calls.find((c) => c.kind === "productsv2.get")!.url.pathname,
    `/androidpublisher/v3/applications/com.travelino.travelino/purchases/productsv2/tokens/${PASS}`,
  );
  assertEquals(h.logs.at(-1)!.outcome, "granted");

  // A second pass two days later extends from the current expiry.
  h.advance(2 * DAY);
  h.google.products.set("pass-2", productResource({ accountId: hash }));
  const second = await (await h.verify(passBody("pass-2"))).json();
  assertEquals(second.expires_at, new Date(Date.parse(end1) + 7 * DAY).toISOString());

  // Retrying the first one changes nothing and asks Google nothing (settled).
  const calls = h.google.calls.length;
  const retry = await (await h.verify(passBody())).json();
  assertEquals(retry.expires_at, second.expires_at);
  assertEquals(h.google.calls.length, calls);
});

Deno.test("verify Trip Pass: pending is shown as pending; granted once Google says purchased", async () => {
  const h = await harness();
  h.google.products.set(PASS, productResource({ state: "PENDING" }));
  const pending = await (await h.verify(passBody())).json();
  assertEquals(pending.is_pro, false);
  assertEquals(pending.purchase.state, "pending");
  assertEquals(h.google.count("products.consume"), 0);

  h.advance(3_600_000);
  h.google.products.set(PASS, productResource({ state: "PURCHASED" }));
  const done = await (await h.verify(passBody())).json();
  assertEquals(done.is_pro, true);
  assertEquals(
    done.expires_at,
    new Date(h.clock.now.getTime() + 7 * DAY).toISOString(),
    "7 days from completion",
  );
  assertEquals(h.google.count("products.consume"), 1);
});

Deno.test("verify Trip Pass: a failed consume keeps the grant and is retried on the next verify", async () => {
  const h = await harness();
  h.google.products.set(PASS, productResource());
  h.google.fail.set("products.consume", 500);
  const first = await (await h.verify(passBody())).json();
  assertEquals(first.is_pro, true);
  assertEquals(first.purchase.consumed, false);
  h.google.fail.delete("products.consume");
  const second = await (await h.verify(passBody())).json();
  assertEquals(second.purchase.consumed, true);
  assertEquals(second.expires_at, first.expires_at, "not granted twice");
  assertEquals(h.google.count("products.consume"), 2);
});

Deno.test("verify Trip Pass: multi-quantity grants days x quantity; canceled grants nothing", async () => {
  const h = await harness();
  h.google.products.set(PASS, productResource({ quantity: 2 }));
  const json = await (await h.verify(passBody())).json();
  assertEquals(json.expires_at, new Date(h.clock.now.getTime() + 14 * DAY).toISOString());
  h.google.products.set("pass-x", productResource({ state: "CANCELLED" }));
  const canceled = await (await h.verify(passBody("pass-x"))).json();
  assertEquals(canceled.purchase.state, "canceled");
  assertEquals(h.google.count("products.consume"), 1);
});

// ── quota, store, logs, health ─────────────────────────────────────────────────

Deno.test("verify: per-user billing_verify limit -> 429 before Google is called", async () => {
  const h = await harness();
  h.store.verifyLimit = 1;
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ state: "SUBSCRIPTION_STATE_PENDING", expiry: null }),
  );
  assertEquals((await h.verify(subBody())).status, 200);
  const res = await h.verify(subBody());
  assertEquals(res.status, 429);
  const err = await errorBody(res);
  assertEquals(err.reason, "quota_exceeded");
  assertEquals(err.bucket, "billing_verify");
  assertEquals(err.scope, "user");
  assertEquals(h.google.count("subscriptionsv2.get"), 1);
});

Deno.test("verify: database unreachable -> 503, fail closed", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource());
  h.store.failure = new Error("db down");
  const res = await h.verify(subBody());
  assertEquals(res.status, 503);
  assertEquals((await errorBody(res)).reason, "upstream_limited");
  assertEquals(h.google.calls.length, 0);
});

Deno.test("verify: a deleted account (no profile) -> 401", async () => {
  const h = await harness();
  h.store.profiles.delete(USER_ID);
  h.google.subscriptions.set(SUB, subscriptionResource());
  const res = await h.verify(subBody());
  assertEquals(res.status, 401);
  assertEquals(h.google.count("subscriptions.acknowledge"), 0);
});

Deno.test("verify: logs hold ids and states only, never tokens or user ids", async () => {
  const h = await harness();
  h.google.subscriptions.set(SUB, subscriptionResource());
  await (await h.verify(subBody())).body?.cancel();
  assertEquals(h.logs.length, 1);
  const entry = h.logs[0];
  assertEquals(entry.fn, "billing");
  assertEquals(entry.route, "verify");
  assertEquals(entry.status, 200);
  assertEquals(entry.product, "travelino_pro");
  assertEquals(entry.kind, "subscription");
  assertEquals(entry.state, "active");
  assertEquals(entry.ref?.length, 12);
  const line = JSON.stringify(h.logs);
  for (const secret of [SUB, USER_ID, GOOD_TOKEN, "ya29."]) {
    assertFalse(line.includes(secret), secret);
  }
});

Deno.test("health: reports configuration; ?check=google gets a token", async () => {
  const h = await harness();
  const res = await h.verify(undefined, { path: "/health", method: "GET" });
  assertEquals(res.status, 200);
  const json = await res.json();
  assertEquals(json.ok, true);
  assertEquals(json.user, USER_ID);
  assertEquals(json.play.package_name, "com.travelino.travelino");
  assertEquals(json.play.products, { travelino_pro: "subscription", trip_pass: "trip_pass" });
  assertFalse(
    JSON.stringify(json).includes("iam.gserviceaccount.com"),
    "service account not shown",
  );
  assertEquals(Object.keys(json.play).sort(), ["package_name", "products"]);
  assertEquals(h.google.calls.length, 0);
  const checked = await (await h.verify(undefined, { path: "/health?check=google", method: "GET" }))
    .json();
  assertEquals(checked.play.google_token, "ok");
  h.google.fail.set("token", 400);
  h.google.issued.clear();
  const failing = await harness();
  failing.google.fail.set("token", 400);
  const bad =
    await (await failing.verify(undefined, { path: "/health?check=google", method: "GET" }))
      .json();
  assertEquals(bad.play.google_token, "error", "no error details to the client");
  const broken = await harness({ env: { ANDROID_PACKAGE_NAME: undefined } });
  const missing = await (await broken.verify(undefined, { path: "/health", method: "GET" })).json();
  assertEquals(missing, { ok: false, user: USER_ID, play: { missing: ["ANDROID_PACKAGE_NAME"] } });
});

// ── refunds before verification, account deletion ─────────────────────────────

Deno.test("verify Trip Pass: refunded before the app verified it (refundableQuantity 0) -> nothing granted", async () => {
  const h = await harness();
  h.google.products.set(PASS, productResource({ refundable: 0 }));
  const json = await (await h.verify(passBody())).json();
  assertEquals(json.is_pro, false);
  assertEquals(json.purchase.state, "refunded");
  assertEquals(h.google.count("products.consume"), 0);
  // A partly refunded multi-quantity pass grants only what's left.
  h.google.products.set("pass-3", productResource({ quantity: 3, refundable: 1 }));
  const partial = await (await h.verify(passBody("pass-3"))).json();
  assertEquals(partial.expires_at, new Date(h.clock.now.getTime() + 7 * DAY).toISOString());
});

Deno.test("verify Trip Pass: deleting the account and claiming the pass again grants no fresh days", async () => {
  const h = await harness();
  // Bought without an account tag (e.g. from the Play Store), verified by user 1.
  h.google.products.set(PASS, productResource());
  const first = await (await h.verify(passBody())).json();
  const end = first.expires_at;
  assertEquals(first.is_pro, true);

  // Three days later user 1 deletes their account; user 2 claims the same token.
  h.advance(3 * DAY);
  h.store.deleteAccount(USER_ID);
  const again = await (await h.verify(passBody(), { token: OTHER_TOKEN })).json();
  assertEquals(again.is_pro, true, "the rest of the original 7 days");
  assertEquals(again.expires_at, end, "counted from the first grant, not from now");
  assertEquals(h.logs.at(-1)!.outcome, "recorded", "not granted again");

  // A week later: claiming it once more gives nothing.
  h.advance(7 * DAY);
  h.store.deleteAccount(OTHER_USER_ID);
  h.store.profiles.add(OTHER_USER_ID);
  const later = await (await h.verify(passBody(), { token: OTHER_TOKEN })).json();
  assertEquals(later.is_pro, false);
  assertEquals(later.purchase.expires_at, end);
});
