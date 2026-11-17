import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:travelino/features/billing/billing_config.dart';
import 'package:travelino/features/billing/data/billing_repository.dart';
import 'package:travelino/features/billing/data/billing_service.dart';
import 'package:travelino/features/billing/data/entitlements.dart';

import 'billing_fakes.dart';

const userId = '7d1c3c7e-5f2a-4d8b-9a37-2b8a1f0e9c11';

void main() {
  late FakeStorePlatform store;
  late FakeBillingApi api;
  late List<PurchaseDetails> pastPurchases;
  late String? signedInUser;
  late BillingService service;
  late List<BillingEvent> events;

  BillingService build({bool withPastQuery = true}) {
    final s = BillingService(
      store: store,
      api: api,
      currentUserId: () => signedInUser,
      queryPastPurchases: withPastQuery ? () async => pastPurchases : null,
      flowResultGrace: const Duration(milliseconds: 10),
    );
    s.events.listen(events.add);
    return s;
  }

  setUp(() {
    store = FakeStorePlatform()..products = [...proSubscription(), tripPass()];
    api = FakeBillingApi();
    pastPurchases = [];
    signedInUser = userId;
    events = [];
    service = build();
  });

  tearDown(() => service.dispose());

  Future<void> settle() => pumpEventQueue();

  group('obfuscated account id', () {
    test('is the lowercase hex SHA-256 of the user id', () {
      expect(
        obfuscatedAccountId('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
      final id = obfuscatedAccountId(userId);
      expect(id, sha256.convert(utf8.encode(userId)).toString());
      // Same as the server's accountHash(): case-insensitive.
      expect(obfuscatedAccountId(userId.toUpperCase()), id);
      expect(id, hasLength(64)); // Play's maximum
      expect(id, matches(RegExp(r'^[0-9a-f]{64}$')));
    });
  });

  group('products', () {
    test('base plans and the Trip Pass with Play prices; offers are not sold', () {
      final offers = BillingService.offersFrom([
        ...proSubscription(withTrialOffer: true),
        tripPass(),
      ]);
      expect(offers.keys, unorderedEquals(StoreOfferKind.values));

      final monthly = offers[StoreOfferKind.monthly]!;
      expect(monthly.price, '€4.99');
      expect(monthly.billingPeriod, 'P1M');
      expect(monthly.basePlanId, 'monthly');
      expect((monthly.details as GooglePlayProductDetails).offerToken,
          'offer-token-monthly');

      final yearly = offers[StoreOfferKind.yearly]!;
      expect(yearly.price, '€29.99');
      expect(yearly.billingPeriod, 'P1Y');

      final pass = offers[StoreOfferKind.tripPass]!;
      expect(pass.price, '€1.99');
      expect(pass.title, 'Trip Pass');
      expect(pass.description, 'Pro limits for 7 days');
    });

    test('loadProducts fills the offers; unavailable billing says so', () async {
      await service.loadProducts();
      expect(service.state.storeAvailable, isTrue);
      expect(service.state.offers, hasLength(3));
      expect(service.state.productsError, isNull);

      final offline = BillingService(
        store: FakeStorePlatform()..available = false,
        api: api,
        currentUserId: () => userId,
      );
      await offline.loadProducts();
      expect(offline.state.storeAvailable, isFalse);
      expect(offline.state.productsError, BillingMessages.billingUnavailable);
      offline.dispose();
    });

    test('no store (not Android): unsupported, buying explains it', () async {
      final none = BillingService(store: null, api: api, currentUserId: () => userId);
      final noneEvents = <BillingEvent>[];
      none.events.listen(noneEvents.add);
      expect(none.isSupported, isFalse);
      expect(none.state.supported, isFalse);
      await none.start();
      await none.buy(StoreOfferKind.monthly);
      await settle();
      expect(noneEvents.single, isA<PurchaseFailedEvent>());
      none.dispose();
    });
  });

  group('buying', () {
    setUp(() => service.start());

    test('a subscription base plan: obfuscated id + its offer token', () async {
      await service.buy(StoreOfferKind.yearly);
      final param = store.nonConsumableBuys.single as GooglePlayPurchaseParam;
      expect(param.productDetails.id, BillingConfig.proSubscriptionId);
      expect(param.offerToken, 'offer-token-yearly');
      expect(param.applicationUserName, obfuscatedAccountId(userId));
      expect(param.applicationUserName, isNot(contains(userId)));
      expect(store.consumableBuys, isEmpty);
      expect(service.state.purchasing, StoreOfferKind.yearly);
    });

    test('the Trip Pass is bought as a consumable that is never consumed here',
        () async {
      await service.buy(StoreOfferKind.tripPass);
      final buy = store.consumableBuys.single;
      expect(buy.autoConsume, isFalse);
      expect(buy.param.productDetails.id, BillingConfig.tripPassId);
      expect(buy.param.applicationUserName, obfuscatedAccountId(userId));
    });

    test('signed out: no purchase sheet', () async {
      signedInUser = null;
      await service.buy(StoreOfferKind.monthly);
      await settle();
      expect(store.nonConsumableBuys, isEmpty);
      expect((events.single as PurchaseFailedEvent).message, BillingMessages.signIn);
    });

    test('a refused launch reports once, preferring the store reason', () async {
      store.launchResult = false;
      await service.buy(StoreOfferKind.monthly);
      await settle();
      expect(service.state.purchasing, isNull);
      expect((events.single as PurchaseFailedEvent).message,
          BillingMessages.couldNotStart);

      events.clear();
      final buying = service.buy(StoreOfferKind.monthly);
      // Play's own reason arrives on the stream while the launch returns.
      store.emit([
        flowResult(PurchaseStatus.error, message: 'BillingResponse.itemAlreadyOwned'),
      ]);
      await buying;
      await settle();
      expect(events, hasLength(1));
      expect((events.single as PurchaseFailedEvent).message,
          BillingMessages.alreadyOwned);
    });

    test('cancel clears the busy state without an error', () async {
      await service.buy(StoreOfferKind.monthly);
      store.emit([flowResult(PurchaseStatus.canceled)]);
      await settle();
      expect(service.state.purchasing, isNull);
      expect(events.single, isA<PurchaseCanceledEvent>());
      expect(api.calls, isEmpty);
    });
  });

  group('purchase updates', () {
    setUp(() => service.start());

    test('purchased → verified by the server → then completed', () async {
      final log = <String>[];
      store.log = log;
      api.log = log;
      api.answers
        ..clear()
        ..add(const Entitlements(isPro: true, source: 'subscription'));
      await service.buy(StoreOfferKind.monthly);
      store.emit([playPurchase(productId: 'travelino_pro', token: 'tok-sub')]);
      await settle();

      expect(api.calls.single,
          (productId: 'travelino_pro', token: 'tok-sub', kind: 'subscription'));
      expect(log, ['verify:tok-sub', 'complete:tok-sub']);
      final verified = events.whereType<PurchaseVerifiedEvent>().single;
      expect(verified.entitlements.isPro, isTrue);
      expect(verified.restored, isFalse);
      expect(service.state.purchasing, isNull);
      expect(service.state.verifying, isFalse);
    });

    test('a Trip Pass is verified as one_time', () async {
      api.answers
        ..clear()
        ..add(const Entitlements(isPro: true, source: 'trip_pass'));
      store.emit([playPurchase(productId: 'trip_pass', token: 'tok-pass')]);
      await settle();
      expect(api.calls.single.kind, 'one_time');
      expect(store.completed, hasLength(1));
    });

    test('pending: shown as pending, not verified, not completed', () async {
      store.emit([
        playPurchase(
          productId: 'travelino_pro',
          state: PurchaseStateWrapper.pending,
        ),
      ]);
      await settle();
      expect(service.state.pendingProductIds, {'travelino_pro'});
      expect(events.single, isA<PurchasePendingEvent>());
      expect(api.calls, isEmpty);
      expect(store.completed, isEmpty);

      // The payment clears: Play reports it purchased.
      store.emit([playPurchase(productId: 'travelino_pro')]);
      await settle();
      expect(service.state.pendingProductIds, isEmpty);
      expect(store.completed, hasLength(1));
    });

    test('a server failure leaves it unacknowledged; the next sync retries',
        () async {
      api.answers
        ..clear()
        ..add(const BillingVerifyException('busy', statusCode: 503))
        ..add(const Entitlements(isPro: true, source: 'subscription'));
      store.emit([playPurchase(productId: 'travelino_pro', token: 'tok-retry')]);
      await settle();
      expect(store.completed, isEmpty);
      expect(events.last, isA<VerificationDeferredEvent>());

      await service.syncPurchases();
      await settle();
      expect(api.calls.map((c) => c.token), ['tok-retry', 'tok-retry']);
      expect(store.completed, hasLength(1));
      expect(events.last, isA<PurchaseVerifiedEvent>());
    });

    test('a final refusal is not completed and not sent again', () async {
      api.answers
        ..clear()
        ..add(const BillingVerifyException(
          'That purchase belongs to another account.',
          statusCode: 409,
          reason: 'purchase_owned_by_other_user',
        ));
      final purchase = playPurchase(productId: 'travelino_pro', token: 'tok-other');
      pastPurchases = [purchase];
      store.emit([purchase]);
      await settle();
      expect(store.completed, isEmpty);
      expect((events.last as PurchaseFailedEvent).message,
          'That purchase belongs to another account.');

      await service.syncPurchases();
      expect(api.calls, hasLength(1));
    });

    test('bought while signed out: confirmed after sign-in', () async {
      signedInUser = null;
      store.emit([playPurchase(productId: 'travelino_pro', token: 'tok-later')]);
      await settle();
      expect(api.calls, isEmpty);
      expect(events.last, isA<VerificationDeferredEvent>());

      signedInUser = userId;
      await service.syncPurchases();
      expect(api.calls.single.token, 'tok-later');
      expect(store.completed, hasLength(1));
    });

    test('products that are not ours are ignored', () async {
      store.emit([playPurchase(productId: 'someone_elses_product')]);
      await settle();
      expect(api.calls, isEmpty);
      expect(events, isEmpty);
    });
  });

  group('sync and restore', () {
    test('sync confirms unacknowledged purchases and owned passes only', () async {
      pastPurchases = [
        playPurchase(productId: 'travelino_pro', token: 'acked', acknowledged: true),
        playPurchase(productId: 'travelino_pro', token: 'unacked'),
        // Acknowledged but still owned: the server should have consumed it.
        playPurchase(productId: 'trip_pass', token: 'pass', acknowledged: true),
        playPurchase(
          productId: 'trip_pass',
          token: 'pending-pass',
          state: PurchaseStateWrapper.pending,
        ),
      ];
      await service.syncPurchases();
      expect(api.calls.map((c) => c.token), unorderedEquals(['unacked', 'pass']));
      expect(service.state.pendingProductIds, {'trip_pass'});
      // Quiet: nothing but the confirmation itself.
      expect(events.whereType<PurchaseFailedEvent>(), isEmpty);
    });

    test('restore sends every owned purchase and summarizes', () async {
      api.answers
        ..clear()
        ..add(const Entitlements(isPro: true, source: 'subscription'))
        ..add(const BillingVerifyException('Not yours', statusCode: 403));
      pastPurchases = [
        playPurchase(productId: 'travelino_pro', token: 'mine', acknowledged: true),
        playPurchase(productId: 'trip_pass', token: 'theirs', acknowledged: true),
        playPurchase(
          productId: 'trip_pass',
          token: 'waiting',
          state: PurchaseStateWrapper.pending,
          status: PurchaseStatus.restored,
        ),
      ];
      await service.restore();
      await settle();
      final summary = events.whereType<RestoreFinishedEvent>().single;
      expect(summary.verified, 1);
      expect(summary.rejected, 1);
      expect(summary.pending, 1);
      expect(summary.rejectionMessage, 'Not yours');
      expect(api.calls.map((c) => c.token), ['mine', 'theirs']);
      expect(service.state.restoring, isFalse);
    });

    test('restore with nothing to restore', () async {
      await service.restore();
      await settle();
      expect(events.whereType<RestoreFinishedEvent>().single.foundNothing, isTrue);
    });

    test('without a past-purchases query, restore asks the store with the obfuscated id',
        () async {
      service.dispose();
      service = build(withPastQuery: false);
      await service.restore();
      expect(store.restoreCalls.single, obfuscatedAccountId(userId));
    });
  });

  group('messages', () {
    test('store errors map to user-facing text', () {
      String text(String raw) => BillingService.purchaseErrorMessage(
            IAPError(source: 'google_play', code: 'purchase_error', message: raw),
          );
      expect(text('BillingResponse.itemAlreadyOwned'), BillingMessages.alreadyOwned);
      expect(text('BillingResponse.networkError'), BillingMessages.network);
      expect(text('BillingResponse.billingUnavailable'),
          BillingMessages.billingUnavailable);
      expect(text('BillingResponse.error'), BillingMessages.failed);
      expect(BillingService.purchaseErrorMessage(null), BillingMessages.failed);
    });
  });

  group('BillingVerifyException', () {
    test('retryable only for network, server and session problems', () {
      expect(const BillingVerifyException('x').isRetryable, isTrue);
      expect(const BillingVerifyException('x', statusCode: 502).isRetryable, isTrue);
      expect(const BillingVerifyException('x', statusCode: 401).isRetryable, isTrue);
      expect(const BillingVerifyException('x', statusCode: 429).isRetryable, isTrue);
      expect(const BillingVerifyException('x', statusCode: 400).isRetryable, isFalse);
      expect(const BillingVerifyException('x', statusCode: 409).isRetryable, isFalse);
      expect(
        const BillingVerifyException('x', statusCode: 400, reason: 'upstream_error')
            .isRetryable,
        isTrue,
      );
    });

    test('reads the function error body', () {
      final e = BillingVerifyException.fromResponse(
        409,
        utf8.encode(jsonEncode({
          'error': {
            'code': 409,
            'status': 'ALREADY_EXISTS',
            'message': 'This purchase belongs to a different Travelino account.',
            'reason': 'purchase_owned_by_other_user',
          },
        })),
      );
      expect(e.message, 'This purchase belongs to a different Travelino account.');
      expect(e.reason, 'purchase_owned_by_other_user');
      expect(e.isRetryable, isFalse);

      final gateway = BillingVerifyException.fromResponse(502, utf8.encode('<html>'));
      expect(gateway.message, BillingVerifyException.offlineMessage);
      expect(gateway.isRetryable, isTrue);
    });
  });

  test('Entitlements from the verify answer', () {
    expect(
      Entitlements.fromJson({
        'is_pro': true,
        'source': 'trip_pass',
        'expires_at': '2026-11-24T10:00:00Z',
      }).expiresAt,
      DateTime.utc(2026, 11, 24, 10).toLocal(),
    );
  });

  test('a stream subscription is only made once', () async {
    final first = service.start();
    final second = service.start();
    expect(identical(first, second), isTrue);
    await first;
  });
}
