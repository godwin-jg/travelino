import { assert, assertEquals, assertRejects } from "@std/assert";
import {
  accessToken,
  GoogleAuthError,
  memoryTokenStore,
  parseServiceAccount,
  signAssertion,
} from "./google_auth.ts";
import { base64Decode, routePath, timingSafeEqual } from "./http.ts";
import { fromProduct, fromSubscription, parseProducts, readPlayConfig } from "./purchase.ts";
import {
  FakeGoogle,
  productResource,
  SA_EMAIL,
  serviceAccountJson,
  subscriptionResource,
  testKey,
} from "./testing.ts";

const PRODUCTS = parseProducts(undefined)!;

Deno.test("PLAY_PRODUCT_IDS: default, custom list, malformed", () => {
  assertEquals([...PRODUCTS], [["travelino_pro", "subscription"], ["trip_pass", "trip_pass"]]);
  assertEquals(
    [...parseProducts(" pro_a:subscription, pass.b:trip_pass\npro_c:subscription ")!],
    [["pro_a", "subscription"], ["pass.b", "trip_pass"], ["pro_c", "subscription"]],
  );
  for (
    const bad of ["pro", "pro:gold", "Pro:subscription", "_x:subscription", "a:subscription,b"]
  ) {
    assertEquals(parseProducts(bad), null, bad);
  }
});

Deno.test("GOOGLE_PLAY_SERVICE_ACCOUNT_JSON: one-line JSON, base64, escaped newlines; junk refused", async () => {
  const json = await serviceAccountJson();
  const direct = parseServiceAccount(json)!;
  assertEquals(direct.clientEmail, SA_EMAIL);
  assert(direct.privateKeyPem.startsWith("-----BEGIN PRIVATE KEY-----\n"));
  assertEquals(direct.privateKeyId, "kid-0123");
  assertEquals(parseServiceAccount(btoa(json)), direct);
  assertEquals(parseServiceAccount(`  ${btoa(json).replace(/(.{76})/g, "$1\n")}  `), direct);
  // Newlines escaped twice (\\n in the JSON text).
  const twice = json.replaceAll("\\n", "\\\\n");
  assertEquals(parseServiceAccount(twice)?.privateKeyPem, direct.privateKeyPem);
  for (
    const bad of [
      undefined,
      "",
      "{",
      "[]",
      btoa("not json"),
      JSON.stringify({
        type: "authorized_user",
        client_email: SA_EMAIL,
        private_key: direct.privateKeyPem,
      }),
      JSON.stringify({ client_email: "nope", private_key: direct.privateKeyPem }),
      JSON.stringify({ client_email: SA_EMAIL, private_key: "not a key" }),
    ]
  ) {
    assertEquals(parseServiceAccount(bad), null, String(bad).slice(0, 40));
  }
  assertEquals("missing" in readPlayConfig({ get: () => undefined }), true);
});

Deno.test("JWT assertion: RS256 over header.claims, verifiable with the key's public half", async () => {
  const { publicKey } = await testKey();
  const sa = parseServiceAccount(await serviceAccountJson())!;
  const jwt = await signAssertion(sa, Date.UTC(2026, 10, 17, 12));
  const [h, c, s] = jwt.split(".");
  assert(!/[+/=]/.test(jwt), "base64url without padding");
  const decode = (x: string) => JSON.parse(new TextDecoder().decode(base64Decode(x)));
  assertEquals(decode(h), { alg: "RS256", typ: "JWT", kid: "kid-0123" });
  assertEquals(decode(c), {
    iss: SA_EMAIL,
    scope: "https://www.googleapis.com/auth/androidpublisher",
    aud: "https://oauth2.googleapis.com/token",
    iat: Date.UTC(2026, 10, 17, 12) / 1000,
    exp: Date.UTC(2026, 10, 17, 13) / 1000,
  });
  assert(
    await crypto.subtle.verify(
      "RSASSA-PKCS1-v1_5",
      publicKey,
      base64Decode(s),
      new TextEncoder().encode(`${h}.${c}`),
    ),
  );
  const broken = {
    ...sa,
    privateKeyPem: "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----",
  };
  await assertRejects(() => signAssertion(broken, Date.now()), GoogleAuthError);
});

Deno.test("access token: concurrent callers share one token request; cached until 5 min before expiry", async () => {
  const { publicKey } = await testKey();
  let now = new Date("2026-11-17T12:00:00Z");
  const google = new FakeGoogle(publicKey, () => now);
  const tokens = memoryTokenStore();
  const sa = parseServiceAccount(await serviceAccountJson())!;
  const [a, b, c] = await Promise.all(
    [1, 2, 3].map(() => accessToken(sa, google.fetch, tokens, () => now)),
  );
  assertEquals(google.count("token"), 1);
  assertEquals(new Set([a, b, c]).size, 1);
  now = new Date(now.getTime() + 54 * 60_000);
  assertEquals(await accessToken(sa, google.fetch, tokens, () => now), a);
  now = new Date(now.getTime() + 2 * 60_000);
  assert((await accessToken(sa, google.fetch, tokens, () => now)) !== a);
  assertEquals(google.count("token"), 2);
  assertEquals(tokens.inflight.size, 0);
  // A refused assertion is a configuration problem, not cached.
  google.fail.set("token", 400);
  await assertRejects(
    () =>
      accessToken(
        { ...sa, clientEmail: "other@x.iam.gserviceaccount.com" },
        google.fetch,
        tokens,
        () => now,
      ),
    GoogleAuthError,
  );
});

Deno.test("subscriptionsv2 -> record: state, expiry, renewal, plan, acknowledgement, ids", () => {
  const states: [string, string][] = [
    ["SUBSCRIPTION_STATE_ACTIVE", "active"],
    ["SUBSCRIPTION_STATE_IN_GRACE_PERIOD", "grace"],
    ["SUBSCRIPTION_STATE_ON_HOLD", "on_hold"],
    ["SUBSCRIPTION_STATE_PAUSED", "paused"],
    ["SUBSCRIPTION_STATE_CANCELED", "canceled"],
    ["SUBSCRIPTION_STATE_EXPIRED", "expired"],
    ["SUBSCRIPTION_STATE_PENDING", "pending"],
    ["SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED", "expired"],
    ["SUBSCRIPTION_STATE_SOMETHING_NEW", "pending"],
  ];
  for (const [google, ours] of states) {
    const r = fromSubscription("t", subscriptionResource({ state: google }), PRODUCTS);
    assert(typeof r !== "string");
    assertEquals(r.state, ours, google);
  }
  const r = fromSubscription(
    "tok",
    subscriptionResource({
      basePlanId: "yearly",
      ack: true,
      autoRenew: false,
      accountId: "abc",
      linked: "old",
      test: true,
    }),
    PRODUCTS,
  );
  assert(typeof r !== "string");
  assertEquals(r.productId, "travelino_pro");
  assertEquals(r.kind, "subscription");
  assertEquals(r.expiresAt, "2026-12-17T12:00:00.000Z");
  assertEquals(r.basePlanId, "yearly");
  assertEquals(r.acknowledged, true);
  assertEquals(r.autoRenewing, false);
  assertEquals(r.obfuscatedAccountId, "abc");
  assertEquals(r.linkedPurchaseToken, "old");
  assertEquals(r.orderId, "GPA.3333-4137-0319-36762");
  assertEquals(r.test, true);
  assertEquals(Object.keys(r.raw).sort(), [
    "acknowledgementState",
    "basePlanId",
    "offerId",
    "regionCode",
    "startTime",
    "subscriptionState",
    "test",
  ]);
  assertEquals(
    fromSubscription("t", subscriptionResource({ productId: "other" }), PRODUCTS),
    "not_ours",
  );
  assertEquals(fromSubscription("t", {}, PRODUCTS), "not_ours");
  assertEquals(
    fromSubscription("t", subscriptionResource({ expiry: null }), PRODUCTS),
    "malformed",
  );
  // Pending without an expiry is fine (nothing is granted).
  const pending = fromSubscription(
    "t",
    subscriptionResource({ state: "SUBSCRIPTION_STATE_PENDING", expiry: null }),
    PRODUCTS,
  );
  assert(typeof pending !== "string" && pending.expiresAt === null);
});

Deno.test("productsv2 -> record: state, quantity, refundable, consumption", () => {
  for (
    const [google, ours] of [["PURCHASED", "active"], ["PENDING", "pending"], [
      "CANCELLED",
      "canceled",
    ]] as const
  ) {
    const r = fromProduct("t", productResource({ state: google }), PRODUCTS);
    assert(typeof r !== "string");
    assertEquals(r.state, ours);
  }
  const r = fromProduct(
    "t",
    productResource({ quantity: 3, refundable: 2, consumed: true, ack: true, accountId: "h" }),
    PRODUCTS,
  );
  assert(typeof r !== "string");
  assertEquals([
    r.productId,
    r.kind,
    r.quantity,
    r.refundableQuantity,
    r.consumed,
    r.acknowledged,
    r.obfuscatedAccountId,
  ], [
    "trip_pass",
    "one_time",
    2, // 3 bought, 1 already refunded: only the 2 not refunded count
    2,
    true,
    true,
    "h",
  ]);
  assertEquals(r.raw.quantity, 3, "the bought quantity is kept in raw");
  const plain = fromProduct("t", productResource(), PRODUCTS);
  assert(typeof plain !== "string");
  assertEquals([plain.quantity, plain.refundableQuantity, plain.consumed], [1, null, false]);
  const refunded = fromProduct("t", productResource({ refundable: 0 }), PRODUCTS);
  assert(typeof refunded !== "string");
  assertEquals(refunded.quantity, 0, "fully refunded: the ledger records it as refunded");
  assertEquals(fromProduct("t", productResource({ productId: "coins" }), PRODUCTS), "not_ours");
});

Deno.test("routePath and timingSafeEqual", async () => {
  assertEquals(routePath("/billing/verify", "billing"), "/verify");
  assertEquals(routePath("/functions/v1/billing/verify/", "billing"), "/verify");
  assertEquals(routePath("/billing-rtdn", "billing-rtdn"), "/");
  assertEquals(routePath("/billing-rtdn", "billing"), "/billing-rtdn");
  assertEquals(routePath("/%E0%A4%A", "billing"), null);
  assert(await timingSafeEqual("abc", "abc"));
  assert(!(await timingSafeEqual("abc", "abd")));
  assert(!(await timingSafeEqual("abc", "abcd")));
  assert(!(await timingSafeEqual("", "x")));
});
