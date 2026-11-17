/** Recording a Play read and finishing the purchase with Google (billing and billing-rtdn). */
import { PlayError } from "./play.ts";
import type { PlayApi } from "./play.ts";
import { entitles } from "./purchase.ts";
import type { BillingStore, PurchaseRecord, UpsertResult } from "./types.ts";

export interface Fulfilment {
  upsert: UpsertResult;
  /** Set when Google refused or couldn't take the acknowledge / consume call. */
  ackFailed: PlayError | null;
  consumeFailed: PlayError | null;
}

/**
 * Records [record] for [userId] (billing_upsert_purchase), then:
 *   subscription  acknowledges it once it's paid for (active, grace or canceled
 *                 but not pending) and not yet acknowledged: unacknowledged
 *                 purchases are refunded by Google after 3 days. A new purchase
 *                 that replaced another (linkedPurchaseToken) ends the old one.
 *   Trip Pass     consumes it once granted (state active), which also
 *                 acknowledges it, so the user can buy another.
 * A refused acknowledge / consume is reported, not thrown: the next read (the
 * app's retry, a notification) tries again. Store errors are thrown.
 */
export async function recordAndFulfil(
  play: PlayApi,
  store: BillingStore,
  userId: string,
  record: PurchaseRecord,
  now: Date,
): Promise<Fulfilment> {
  const upsert = await store.upsertPurchase(userId, record, now);
  const result: Fulfilment = { upsert, ackFailed: null, consumeFailed: null };
  if (upsert.outcome !== "recorded" && upsert.outcome !== "stale") return result;
  const token = record.purchaseToken;

  if (record.kind === "subscription") {
    const paid = upsert.state === "active" || upsert.state === "grace" ||
      upsert.state === "canceled";
    if (paid && record.state !== "pending" && !upsert.acknowledged && !record.acknowledged) {
      try {
        await play.acknowledgeSubscription(record.productId, token);
        await store.setFlags(token, { acknowledged: true });
        upsert.acknowledged = true;
      } catch (e) {
        if (!(e instanceof PlayError)) throw e;
        result.ackFailed = e;
      }
    }
    const linked = record.linkedPurchaseToken;
    if (linked && linked !== token && entitles(upsert.state, upsert.expiresAt, now)) {
      await store.markReplaced(linked);
    }
    return result;
  }

  if (upsert.state === "active" && !upsert.consumed) {
    try {
      await play.consumeProduct(record.productId, token);
      await store.setFlags(token, { consumed: true, acknowledged: true });
      upsert.consumed = true;
      upsert.acknowledged = true;
    } catch (e) {
      if (!(e instanceof PlayError)) throw e;
      result.consumeFailed = e;
    }
  }
  return result;
}
