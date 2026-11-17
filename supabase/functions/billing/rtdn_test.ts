import { assertEquals, assertFalse } from "@std/assert";
import { accountHash } from "./purchase.ts";
import {
  errorBody,
  harness,
  oneTimeNotification,
  OTHER_TOKEN,
  OTHER_USER_ID,
  productResource,
  RTDN_SECRET,
  subscriptionNotification,
  subscriptionResource,
  testNotification,
  USER_ID,
  voidedNotification,
} from "./testing.ts";
import type { Harness } from "./testing.ts";

const SUB = "sub-token.AO-J1Oz_0002";
const PASS = "pass-token.AO-J1Oz_0002";
const DAY = 86_400_000;

// RTDN notificationType values (developer.android.com/google/play/billing/rtdn-reference).
const RECOVERED = 1, RENEWED = 2, CANCELED = 3, PURCHASED = 4, ON_HOLD = 5, IN_GRACE = 6;
const PAUSED = 10, REVOKED = 12, EXPIRED = 13;
const ONE_TIME_PURCHASED = 1, ONE_TIME_CANCELED = 2;

/** A subscriber the app has already verified. */
async function subscribed(h: Harness, token = SUB, expiry = new Date(Date.UTC(2026, 11, 17, 12))) {
  h.google.subscriptions.set(token, subscriptionResource({ expiry }));
  const res = await h.verify({
    product_id: "travelino_pro",
    purchase_token: token,
    kind: "subscription",
  });
  assertEquals(res.status, 200);
  await res.body?.cancel();
}

async function outcome(res: Response): Promise<string> {
  return (await res.json()).outcome;
}

Deno.test("rtdn: the shared token is required (401), and must be configured (503)", async () => {
  const h = await harness();
  for (const secret of [null, "", "wrong", RTDN_SECRET.slice(0, -1), RTDN_SECRET + "x"]) {
    const res = await h.rtdn(testNotification(), { secret });
    assertEquals(res.status, 401, String(secret));
    assertEquals((await errorBody(res)).reason, "unauthenticated");
  }
  assertEquals((await h.rtdn(testNotification())).status, 200);
  const unset = await harness({ env: { PLAY_RTDN_TOKEN: undefined } });
  const res = await unset.rtdn(testNotification(), { secret: "anything" });
  assertEquals(res.status, 503);
  assertEquals((await errorBody(res)).reason, "not_configured");
  assertEquals(h.google.calls.length + unset.google.calls.length, 0);
});

Deno.test("rtdn: anything that can never succeed is acknowledged (200), not retried", async () => {
  const h = await harness();
  const cases: [string, Parameters<Harness["rtdn"]>[1]][] = [
    ["malformed", { body: "not json" }],
    ["malformed", { body: JSON.stringify({ message: { data: "%%%not-base64" } }) }],
    ["malformed", { body: JSON.stringify({ message: { data: btoa("not json") } }) }],
    ["malformed", { body: JSON.stringify({ hello: "world" }) }],
    ["too_large", { body: "x".repeat(70 * 1024) }],
  ];
  for (const [want, opts] of cases) {
    const res = await h.rtdn(null, opts);
    assertEquals(res.status, 200);
    assertEquals(await outcome(res), want);
  }
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification(SUB, RENEWED, "com.other.app"))),
    "other_package",
  );
  assertEquals(await outcome(await h.rtdn(testNotification())), "test");
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification("bad token!", RENEWED))),
    "malformed",
  );
  assertEquals(
    await outcome(await h.rtdn({ packageName: "com.travelino.travelino", version: "1.0" })),
    "ignored",
  );
  assertEquals((await h.rtdn(testNotification(), { method: "GET" })).status, 404);
  assertEquals(h.google.calls.length, 0);
});

Deno.test("rtdn: an unknown token is acknowledged without a Play call (the app verifies it later)", async () => {
  const h = await harness();
  for (const type of [RENEWED, CANCELED, EXPIRED, ON_HOLD]) {
    const res = await h.rtdn(subscriptionNotification("never-seen", type));
    assertEquals(res.status, 200);
    assertEquals(await outcome(res), "unknown_token");
  }
  assertEquals(
    await outcome(await h.rtdn(oneTimeNotification("never-seen", ONE_TIME_PURCHASED))),
    "unknown_token",
  );
  assertEquals(await outcome(await h.rtdn(voidedNotification("never-seen", 1))), "unknown_token");
  assertEquals(h.google.calls.length, 0);
});

Deno.test("rtdn: state transitions are re-read from Google and recorded", async () => {
  const h = await harness();
  await subscribed(h);
  const transitions: [number, Record<string, unknown>, string, boolean][] = [
    [RENEWED, { expiry: new Date(Date.UTC(2027, 0, 17, 12)) }, "active", true],
    [
      CANCELED,
      {
        state: "SUBSCRIPTION_STATE_CANCELED",
        autoRenew: false,
        expiry: new Date(Date.UTC(2027, 0, 17, 12)),
      },
      "canceled",
      true,
    ],
    [
      IN_GRACE,
      { state: "SUBSCRIPTION_STATE_IN_GRACE_PERIOD", expiry: new Date(Date.UTC(2026, 10, 20)) },
      "grace",
      true,
    ],
    [
      ON_HOLD,
      { state: "SUBSCRIPTION_STATE_ON_HOLD", expiry: new Date(Date.UTC(2026, 10, 10)) },
      "on_hold",
      false,
    ],
    [RECOVERED, { expiry: new Date(Date.UTC(2026, 11, 20)) }, "active", true],
    [
      PAUSED,
      { state: "SUBSCRIPTION_STATE_PAUSED", expiry: new Date(Date.UTC(2026, 11, 20)) },
      "paused",
      false,
    ],
    [RECOVERED, { expiry: new Date(Date.UTC(2026, 11, 25)) }, "active", true],
    [
      EXPIRED,
      {
        state: "SUBSCRIPTION_STATE_EXPIRED",
        autoRenew: false,
        expiry: new Date(Date.UTC(2026, 10, 16)),
      },
      "expired",
      false,
    ],
  ];
  for (const [type, resource, state, pro] of transitions) {
    h.advance(60_000);
    h.google.subscriptions.set(SUB, subscriptionResource({ ack: true, ...resource }));
    const res = await h.rtdn(subscriptionNotification(SUB, type));
    assertEquals(res.status, 200, `type ${type}`);
    assertEquals(await outcome(res), "updated");
    const ent = await h.store.entitlements(USER_ID);
    assertEquals(h.store.row(SUB)!.state, state, `type ${type}`);
    assertEquals(ent.is_pro, pro, `type ${type} -> Pro ${pro}`);
    assertEquals(ent.subscription_state, state);
  }
  assertEquals(h.logs.at(-1)!.type, `subscription:${EXPIRED}`);
  assertEquals(h.logs.at(-1)!.state, "expired");
});

Deno.test("rtdn: a revoked subscription (Google shows it expired) loses Pro at once", async () => {
  const h = await harness();
  await subscribed(h);
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({
      state: "SUBSCRIPTION_STATE_EXPIRED",
      autoRenew: false,
      ack: true,
      expiry: h.clock.now,
    }),
  );
  h.advance(1000);
  assertEquals(await outcome(await h.rtdn(subscriptionNotification(SUB, REVOKED))), "updated");
  assertEquals((await h.store.entitlements(USER_ID)).is_pro, false);
});

Deno.test("rtdn: a new purchase linked to a known subscription is credited to its owner and acknowledged", async () => {
  const h = await harness();
  await subscribed(h, "old-sub");
  h.google.subscriptions.set(
    "new-sub",
    subscriptionResource({
      linked: "old-sub",
      basePlanId: "yearly",
      expiry: new Date(Date.UTC(2027, 10, 17)),
    }),
  );
  const res = await h.rtdn(subscriptionNotification("new-sub", PURCHASED));
  assertEquals(await outcome(res), "attributed");
  assertEquals(h.store.row("new-sub")!.userId, USER_ID);
  assertEquals(h.store.row("new-sub")!.acknowledged, true);
  assertEquals(h.store.row("old-sub")!.state, "expired");
  assertEquals((await h.store.entitlements(USER_ID)).base_plan_id, "yearly");
});

Deno.test("rtdn: a resubscribe from the Play Store (outOfAppPurchaseContext) is credited and acknowledged", async () => {
  const h = await harness();
  await subscribed(h, "expired-sub", new Date(Date.UTC(2026, 9, 1)));
  h.google.subscriptions.set("resub", subscriptionResource({ expiredToken: "expired-sub" }));
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification("resub", PURCHASED))),
    "attributed",
  );
  assertEquals(h.store.row("resub")!.userId, USER_ID);
  assertEquals(h.google.count("subscriptions.acknowledge"), 2);
});

Deno.test("rtdn: a linked purchase the app tagged for another account is not credited to the old owner", async () => {
  const h = await harness();
  await subscribed(h, "old-sub");
  h.google.subscriptions.set(
    "new-sub",
    subscriptionResource({ linked: "old-sub", accountId: await accountHash(OTHER_USER_ID) }),
  );
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification("new-sub", PURCHASED))),
    "unattributed",
  );
  assertEquals(h.store.row("new-sub"), undefined);
  assertEquals(h.store.row("old-sub")!.state, "active");
  // A purchase with nothing to link: left for the app to verify.
  h.google.subscriptions.set("lonely", subscriptionResource());
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification("lonely", PURCHASED))),
    "unattributed",
  );
});

Deno.test("rtdn: voided subscription -> refunded and Pro revoked when Google shows it revoked (expired)", async () => {
  const h = await harness();
  await subscribed(h);
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({
      state: "SUBSCRIPTION_STATE_EXPIRED",
      autoRenew: false,
      ack: true,
      expiry: h.clock.now,
    }),
  );
  h.advance(1000);
  assertEquals(await outcome(await h.rtdn(voidedNotification(SUB, 1))), "refunded");
  assertEquals(h.store.row(SUB)!.state, "refunded");
  assertEquals((await h.store.entitlements(USER_ID)).is_pro, false);
  assertEquals((await h.store.entitlements(USER_ID)).subscription_state, "refunded");
  // A subscription always follows Google: should Google ever report it active
  // again, the user is Pro again (a revoked token stays expired in practice).
  h.google.subscriptions.set(SUB, subscriptionResource({ ack: true }));
  h.advance(1000);
  await h.rtdn(subscriptionNotification(SUB, RENEWED));
  assertEquals(h.store.row(SUB)!.state, "active");
});

Deno.test("rtdn: voided subscription that Google still keeps (refund without revoke) stays Pro", async () => {
  const h = await harness();
  await subscribed(h);
  h.advance(1000);
  assertEquals(await outcome(await h.rtdn(voidedNotification(SUB, 1))), "voided_not_revoked");
  assertEquals((await h.store.entitlements(USER_ID)).is_pro, true);
});

Deno.test("rtdn: an earlier order voided while the subscription is on hold doesn't block its recovery", async () => {
  const h = await harness();
  await subscribed(h);
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({
      state: "SUBSCRIPTION_STATE_ON_HOLD",
      ack: true,
      expiry: new Date(Date.UTC(2026, 10, 10)),
    }),
  );
  h.advance(1000);
  assertEquals(await outcome(await h.rtdn(voidedNotification(SUB, 1))), "voided_not_revoked");
  assertEquals(h.store.row(SUB)!.state, "on_hold");
  // The user fixes their payment: Google recovers the same token.
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ ack: true, expiry: new Date(Date.UTC(2026, 11, 20)) }),
  );
  h.advance(1000);
  assertEquals(await outcome(await h.rtdn(subscriptionNotification(SUB, RECOVERED))), "updated");
  assertEquals((await h.store.entitlements(USER_ID)).is_pro, true);
  // And the app's own verify sees it too (not answered from a stale ledger state).
  h.advance(11 * 60_000);
  const res = await h.verify({
    product_id: "travelino_pro",
    purchase_token: SUB,
    kind: "subscription",
  });
  assertEquals((await res.json()).is_pro, true);
});

Deno.test("rtdn: a Trip Pass voided before the app verified it never grants; an unknown voided subscription is ignored", async () => {
  const h = await harness();
  assertEquals(
    await outcome(await h.rtdn(voidedNotification("early-pass", 2, 1))),
    "voided_unknown",
  );
  // Google still shows it PURCHASED (no refundableQuantity): the history wins.
  h.google.products.set("early-pass", productResource());
  const res = await h.verify({
    product_id: "trip_pass",
    purchase_token: "early-pass",
    kind: "one_time",
  });
  const json = await res.json();
  assertEquals(json.is_pro, false);
  assertEquals(json.purchase.state, "refunded");
  assertEquals(h.google.count("products.consume"), 0);
  assertEquals(await outcome(await h.rtdn(voidedNotification("early-sub", 1, 1))), "unknown_token");
  assertEquals(
    await outcome(await h.rtdn(voidedNotification("early-partial", 2, 2))),
    "unknown_token",
  );
});

Deno.test("rtdn: Trip Pass completed after pending is granted and consumed; canceled later is revoked", async () => {
  const h = await harness();
  h.google.products.set(PASS, productResource({ state: "PENDING" }));
  const res = await h.verify({ product_id: "trip_pass", purchase_token: PASS, kind: "one_time" });
  assertEquals((await res.json()).purchase.state, "pending");

  h.advance(3_600_000);
  h.google.products.set(PASS, productResource({ state: "PURCHASED" }));
  assertEquals(
    await outcome(await h.rtdn(oneTimeNotification(PASS, ONE_TIME_PURCHASED))),
    "granted",
  );
  const ent = await h.store.entitlements(USER_ID);
  assertEquals(ent.is_pro, true);
  assertEquals(ent.source, "trip_pass");
  assertEquals(ent.expires_at, new Date(h.clock.now.getTime() + 7 * DAY).toISOString());
  assertEquals(h.google.count("products.consume"), 1);

  // Delivered twice (Pub/Sub at-least-once): no second grant.
  assertEquals(
    await outcome(await h.rtdn(oneTimeNotification(PASS, ONE_TIME_PURCHASED))),
    "updated",
  );
  assertEquals((await h.store.entitlements(USER_ID)).expires_at, ent.expires_at);

  h.advance(60_000);
  h.google.products.set(PASS, productResource({ state: "CANCELLED", consumed: true, ack: true }));
  assertEquals(
    await outcome(await h.rtdn(oneTimeNotification(PASS, ONE_TIME_CANCELED))),
    "updated",
  );
  assertEquals((await h.store.entitlements(USER_ID)).is_pro, false);
});

Deno.test("rtdn: voided Trip Pass -> refunded, later passes move up; partial refund keeps the rest", async () => {
  const h = await harness();
  for (const [token, quantity] of [["pass-a", 1], ["pass-b", 3]] as const) {
    h.google.products.set(token, productResource({ quantity }));
    await (await h.verify({ product_id: "trip_pass", purchase_token: token, kind: "one_time" }))
      .body?.cancel();
  }
  const start = h.clock.now.getTime();
  assertEquals(
    (await h.store.entitlements(USER_ID)).expires_at,
    new Date(start + 28 * DAY).toISOString(),
  );

  assertEquals(await outcome(await h.rtdn(voidedNotification("pass-a", 2, 1))), "refunded");
  assertEquals(
    (await h.store.entitlements(USER_ID)).expires_at,
    new Date(start + 21 * DAY).toISOString(),
  );

  // Quantity-based partial refund: Google's refundableQuantity says 1 left.
  h.google.products.set(
    "pass-b",
    productResource({ quantity: 3, refundable: 1, consumed: true, ack: true }),
  );
  assertEquals(await outcome(await h.rtdn(voidedNotification("pass-b", 2, 2))), "partial");
  assertEquals(
    (await h.store.entitlements(USER_ID)).expires_at,
    new Date(start + 7 * DAY).toISOString(),
  );
  // The same notification again takes nothing more.
  assertEquals(await outcome(await h.rtdn(voidedNotification("pass-b", 2, 2))), "unchanged");
  assertEquals(h.store.row("pass-b")!.quantity, 1);
});

Deno.test("rtdn: Google or the database unreachable -> 503 so Pub/Sub redelivers", async () => {
  const h = await harness();
  await subscribed(h);
  for (const failure of [500, 429, "network"] as const) {
    h.google.fail.set("subscriptionsv2.get", failure);
    const res = await h.rtdn(subscriptionNotification(SUB, RENEWED));
    assertEquals(res.status, 503, String(failure));
  }
  h.google.fail.clear();
  h.google.fail.set("subscriptionsv2.get", 410);
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification(SUB, RENEWED))),
    "gone",
    "token Google forgot: ack",
  );
  h.google.fail.clear();
  h.store.failure = new Error("db down");
  assertEquals((await h.rtdn(subscriptionNotification(SUB, RENEWED))).status, 503);
  h.store.failure = null;
  const unconfigured = await harness({ env: { GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: undefined } });
  assertEquals((await unconfigured.rtdn(testNotification())).status, 503);
});

Deno.test("rtdn: a missed acknowledge is retried through redelivery (503)", async () => {
  const h = await harness();
  await subscribed(h, "old-sub");
  h.google.subscriptions.set("new-sub", subscriptionResource({ linked: "old-sub" }));
  h.google.fail.set("subscriptions.acknowledge", 503);
  const res = await h.rtdn(subscriptionNotification("new-sub", PURCHASED));
  assertEquals(res.status, 503);
  assertEquals(h.store.row("new-sub")!.acknowledged, false);
  h.google.fail.clear();
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification("new-sub", PURCHASED))),
    "updated",
  );
  assertEquals(h.store.row("new-sub")!.acknowledged, true);
});

Deno.test("rtdn: an unwrapped push body (payload unwrapping on) works too", async () => {
  const h = await harness();
  await subscribed(h);
  h.google.subscriptions.set(
    SUB,
    subscriptionResource({ ack: true, expiry: new Date(Date.UTC(2027, 1, 1)) }),
  );
  h.advance(1000);
  assertEquals(
    await outcome(await h.rtdn(subscriptionNotification(SUB, RENEWED), { wrap: false })),
    "updated",
  );
  assertEquals(h.store.row(SUB)!.expiresAt, new Date(Date.UTC(2027, 1, 1)).toISOString());
});

Deno.test("rtdn: logs carry types, outcomes and states only", async () => {
  const h = await harness();
  await subscribed(h);
  await (await h.rtdn(subscriptionNotification(SUB, RENEWED))).body?.cancel();
  const entry = h.logs.at(-1)!;
  assertEquals(entry.fn, "billing-rtdn");
  assertEquals(entry.type, `subscription:${RENEWED}`);
  assertEquals(entry.outcome, "updated");
  const line = JSON.stringify(h.logs);
  for (const secret of [SUB, USER_ID, RTDN_SECRET, OTHER_TOKEN, "ya29."]) {
    assertFalse(line.includes(secret), secret);
  }
});
