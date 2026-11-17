import { assert, assertEquals, assertFalse } from "@std/assert";
import { adUnitKey, MAX_AGE_MS, parseAdUnits, timestampMs } from "./handler.ts";
import { derToP1363, splitSignedQuery } from "./ssv.ts";
import {
  AD_UNIT,
  callbackQuery,
  GHOST_ID,
  GOOGLE_TEST_AD_UNIT,
  harness,
  p1363ToDer,
  signingKey,
  signQuery,
  USER_ID,
} from "./testing.ts";

async function body(res: Response): Promise<Record<string, unknown>> {
  return await res.json();
}

// ── granting ────────────────────────────────────────────────────────────────────

Deno.test("ssv: a valid callback grants one bonus unit; a retried one is a duplicate; the 4th is capped", async () => {
  const h = await harness();
  const res = await h.call(await h.signed());
  assertEquals(res.status, 200);
  assertEquals(await body(res), { ok: true, outcome: "granted", bonus: 1, bonus_cap: 3 });
  assertEquals(h.grants.calls[0], [
    USER_ID,
    "18fa792de1bca816048293fc71035638",
    AD_UNIT,
    1,
    "plan",
  ]);

  // AdMob retries the same callback (up to 5 times): no second grant.
  const again = await h.call(await h.signed());
  assertEquals(again.status, 200);
  assertEquals((await body(again)).outcome, "duplicate");

  for (const [txn, want] of [["t2", "granted"], ["t3", "granted"], ["t4", "capped"]]) {
    const r = await h.call(await h.signed({ transactionId: txn }));
    assertEquals(r.status, 200);
    assertEquals((await body(r)).outcome, want, txn);
  }
  assertEquals(h.grants.bonus.get(USER_ID), 3);
  assertEquals(h.keyServer.count(), 1, "keys fetched once and cached");
});

Deno.test("ssv: AdMob's Verify URL test: valid signature but no / unknown user or a test ad unit -> 200, nothing granted", async () => {
  const h = await harness();
  const cases: [Parameters<typeof h.signed>[0], string, string | undefined][] = [
    [{ userId: null }, "ignored", "no_user"],
    [{ userId: "" }, "ignored", "no_user"],
    [{ userId: "test-user" }, "ignored", "no_user"],
    [{ adUnit: GOOGLE_TEST_AD_UNIT }, "ignored", "ad_unit_not_allowed"],
    [{ adUnit: "" }, "ignored", "ad_unit_not_allowed"],
    [{ transactionId: null }, "ignored", "no_transaction"],
    [{ transactionId: "not hex!" }, "ignored", "no_transaction"],
    [{ userId: GHOST_ID }, "no_account", undefined],
  ];
  for (const [o, outcome, reason] of cases) {
    const res = await h.call(await h.signed(o));
    assertEquals(res.status, 200, JSON.stringify(o));
    const json = await body(res);
    assertEquals(json.outcome, outcome, JSON.stringify(o));
    assertEquals(json.reason, reason, JSON.stringify(o));
  }
  assertEquals(h.grants.bonus.size, 0);
});

Deno.test("ssv: a callback signed with AdMob's published test key -> 200 ignored (never granted)", async () => {
  const h = await harness();
  const res = await h.call(await signQuery(callbackQuery(), h.testKey));
  assertEquals(res.status, 200);
  assertEquals(await body(res), { ok: true, outcome: "ignored", reason: "test_key" });
  assertEquals(h.grants.calls.length, 0);
});

Deno.test("ssv: not configured (no ad unit ids) -> 200 ignored, logged as an error", async () => {
  const h = await harness({ env: { ADMOB_REWARDED_AD_UNIT_IDS: undefined } });
  const res = await h.call(await h.signed());
  assertEquals(res.status, 200);
  assertEquals((await body(res)).reason, "not_configured");
  assertEquals(h.grants.calls.length, 0);
});

Deno.test("ssv: ad unit ids are accepted as full ids or the numeric part", async () => {
  assertEquals([...parseAdUnits("ca-app-pub-1/123, 456\nca-app-pub-2/789 , bogus")], [
    "123",
    "456",
    "789",
  ]);
  assertEquals(adUnitKey(" ca-app-pub-3940256099942544/5224354917 "), "5224354917");
  const h = await harness({ env: { ADMOB_REWARDED_AD_UNIT_IDS: AD_UNIT } });
  assertEquals((await body(await h.call(await h.signed()))).outcome, "granted");
  const other = await harness({ env: { ADMOB_REWARDED_AD_UNIT_IDS: "ca-app-pub-1/1111111111" } });
  assertEquals((await body(await other.call(await other.signed()))).reason, "ad_unit_not_allowed");
});

// ── signatures ─────────────────────────────────────────────────────────────────

Deno.test("ssv: a tampered callback -> 403 bad_signature, nothing granted", async () => {
  const h = await harness();
  const good = await h.signed();
  const tampered = [
    good.replace(`user_id=${USER_ID}`, `user_id=${GHOST_ID}`),
    good.replace("reward_amount=1", "reward_amount=50"),
    good.replace("transaction_id=18fa", "transaction_id=28fa"),
    `${good.split("&signature=")[0]}&extra=1&signature=${good.split("&signature=")[1]}`,
  ];
  for (const query of tampered) {
    const res = await h.call(query);
    assertEquals(res.status, 403, query.slice(0, 60));
    const err = (await body(res)).error as Record<string, unknown>;
    assertEquals(err.reason, "bad_signature");
    assertEquals(err.status, "PERMISSION_DENIED");
  }
  // Signed by a key AdMob never published, under a real key id.
  const forger = await signingKey(h.prodKey.keyId);
  assertEquals((await h.call(await signQuery(callbackQuery(), forger))).status, 403);
  assertEquals(h.grants.calls.length, 0);
});

Deno.test("ssv: not an SSV callback -> 400 bad_request; a bare GET (reachability check) -> 200", async () => {
  const h = await harness();
  const bare = await h.call("");
  assertEquals(bare.status, 200);
  assertEquals(await body(bare), { ok: true, outcome: "ignored", reason: "no_query" });
  const good = await h.signed();
  const [unsigned, sigPart] = good.split("&signature=");
  for (
    const query of [
      unsigned,
      `${unsigned}&key_id=1`,
      `signature=${sigPart}`,
      `${unsigned}&signature=${sigPart.split("&key_id=")[0]}`,
      `${unsigned}&signature=${sigPart}x`,
      `${unsigned}&signature=%%%&key_id=1`,
      `${unsigned}&signature=AAAA&key_id=1`,
    ]
  ) {
    const res = await h.call(query);
    assertEquals(res.status, 400, query.slice(-40));
    assertEquals(((await body(res)).error as Record<string, unknown>).reason, "bad_request");
  }
});

Deno.test("ssv: rotated keys: an unknown key id refetches once (at most once a minute), a new key then verifies", async () => {
  const h = await harness();
  assertEquals((await h.call(await h.signed())).status, 200);
  assertEquals(h.keyServer.count(), 1);

  const unknown = await signQuery(callbackQuery({ transactionId: "u1" }), h.prodKey, {
    keyId: "42",
  });
  h.clock.now += 61_000;
  assertEquals((await h.call(unknown)).status, 403);
  assertEquals(h.keyServer.count(), 2, "refetched for the unknown id");
  assertEquals((await h.call(unknown)).status, 403);
  assertEquals(h.keyServer.count(), 2, "not again within a minute");

  const rotated = await signingKey("4000000001");
  h.keyServer.prod.push(rotated);
  h.clock.now += 61_000;
  const res = await h.call(
    await signQuery(callbackQuery({ transactionId: "r1" }, h.clock.now), rotated),
  );
  assertEquals(res.status, 200);
  assertEquals((await body(res)).outcome, "granted");
  assertEquals(h.keyServer.count(), 3);
});

Deno.test("ssv: keys are never used past 24 h; a key-server outage -> 503 (AdMob retries)", async () => {
  const h = await harness();
  h.keyServer.fail = "network";
  assertEquals((await h.call(await h.signed())).status, 503, "no keys at all yet");
  h.keyServer.fail = null;
  assertEquals((await h.call(await h.signed())).status, 200);
  h.clock.now += 24 * 3_600_000 + 1;
  assertEquals((await h.call(await h.signed({ transactionId: "a2" }))).status, 200);
  assertEquals(h.keyServer.count(), 3, "refreshed after 24 h");

  // Within the 24 h a failing refresh (for an unknown key id) keeps the keys.
  h.keyServer.fail = 500;
  h.clock.now += 2 * 60_000;
  const unknown = await signQuery(callbackQuery({ transactionId: "a3" }, h.clock.now), h.prodKey, {
    keyId: "77",
  });
  assertEquals((await h.call(unknown)).status, 403);
  assertEquals((await h.call(await h.signed({ transactionId: "a4" }))).status, 200);

  // Past 24 h the old keys are dropped: 503 until the key server answers again.
  h.clock.now += 24 * 3_600_000;
  assertEquals((await h.call(await h.signed({ transactionId: "a5" }))).status, 503);
  h.keyServer.fail = null;
  assertEquals((await h.call(await h.signed({ transactionId: "a5" }))).status, 200);
});

Deno.test("ssv: signed content may be percent-decoded (like Tink's URI#getQuery) or raw; base64 variants accepted", async () => {
  const h = await harness();
  const query = callbackQuery(
    { customData: "level=7&mode=trip plan", transactionId: "c1" },
    h.clock.now,
  );
  assert(query.includes("custom_data=level%3D7%26mode%3Dtrip%20plan"));
  const decodedSigned = await signQuery(query, h.prodKey, {
    signedText: decodeURIComponent(query),
  });
  assertEquals((await body(await h.call(decodedSigned))).outcome, "granted");
  const rawSigned = await signQuery(
    callbackQuery({ customData: "x y", transactionId: "c2" }, h.clock.now),
    h.prodKey,
  );
  assertEquals((await body(await h.call(rawSigned))).outcome, "granted");
  const padded = await signQuery(callbackQuery({ transactionId: "c3" }, h.clock.now), h.prodKey, {
    padding: true,
  });
  assertEquals((await h.call(padded)).status, 200);
  const standard = await signQuery(callbackQuery({ transactionId: "c4" }, h.clock.now), h.prodKey, {
    urlSafe: false,
    padding: true,
  });
  assertEquals((await h.call(standard)).status, 200);
});

Deno.test("ssv: callbacks older than 30 days are ignored; ms, s and µs timestamps understood", async () => {
  assertEquals(timestampMs("1763380800000"), 1763380800000);
  assertEquals(timestampMs("1763380800"), 1763380800000);
  assertEquals(timestampMs("1507770365237823"), 1507770365237);
  for (const bad of [null, "", "abc", "-5", "12", "1e12"]) {
    assertEquals(timestampMs(bad), null, String(bad));
  }
  const h = await harness();
  const old = String(h.clock.now - MAX_AGE_MS - 1000);
  assertEquals((await body(await h.call(await h.signed({ timestamp: old })))).reason, "stale");
  const recentMicros = String((h.clock.now - 5000) * 1000);
  assertEquals(
    (await body(await h.call(await h.signed({ timestamp: recentMicros })))).outcome,
    "granted",
  );
  // An unreadable timestamp doesn't block a reward (dedupe still applies).
  assertEquals(
    (await body(await h.call(await h.signed({ timestamp: "?", transactionId: "t9" })))).outcome,
    "granted",
  );
});

// ── plumbing ───────────────────────────────────────────────────────────────────

Deno.test("ssv: database down -> 503 (AdMob retries); wrong method or path -> 404", async () => {
  const h = await harness();
  h.grants.failure = new Error("db down");
  assertEquals((await h.call(await h.signed())).status, 503);
  h.grants.failure = null;
  assertEquals((await h.call(await h.signed(), { method: "POST" })).status, 404);
  assertEquals((await h.call(await h.signed(), { path: "/admob-ssv/extra" })).status, 404);
  for (const path of ["/functions/v1/admob-ssv", "/admob-ssv/", "/"]) {
    const res = await h.call(await h.signed({ transactionId: `p${path.length}` }), { path });
    assertEquals(res.status, 200, path);
    await res.body?.cancel();
  }
});

Deno.test("ssv: logs carry outcome, reason and ad unit only", async () => {
  const h = await harness();
  await (await h.call(await h.signed())).body?.cancel();
  await (await h.call(await h.signed({ userId: null }))).body?.cancel();
  assertEquals(h.logs.map((l) => [l.status, l.outcome, l.reason, l.ad_unit]), [
    [200, "granted", undefined, AD_UNIT],
    [200, "ignored", "no_user", AD_UNIT],
  ]);
  const line = JSON.stringify(h.logs);
  for (const secret of [USER_ID, "18fa792de1bca816048293fc71035638"]) {
    assertFalse(line.includes(secret));
  }
});

Deno.test("DER -> P1363: short and padded integers; malformed input refused", () => {
  const r = new Uint8Array(32).fill(0x11);
  r[0] = 0;
  r[1] = 0x05; // r has a leading zero byte: DER drops it (31 bytes)
  const s = new Uint8Array(32).fill(0xee); // high bit set: DER adds 0x00 (33 bytes)
  const raw = new Uint8Array([...r, ...s]);
  const der = p1363ToDer(raw);
  assertEquals(der[3], 31);
  assertEquals(der[4 + 31 + 1], 33);
  assertEquals(derToP1363(der), raw);
  for (
    const bad of [
      new Uint8Array([]),
      new Uint8Array([0x31, 0x02, 0x02, 0x00]),
      der.subarray(0, der.length - 1),
      new Uint8Array([...der, 0x00]),
      new Uint8Array([0x30, 0x06, 0x02, 0x01, 0x01, 0x03, 0x01, 0x01]),
    ]
  ) {
    assertEquals(derToP1363(bad), null);
  }
  assertEquals(splitSignedQuery("a=1&signature=QUFBQUFBQUFBQQ&key_id=12x"), null);
  assertEquals(splitSignedQuery("a=1&signature=QUFBQUFBQUFBQQ&key_id=12")?.keyId, "12");
});
