import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';

import '../billing_config.dart';
import 'billing_repository.dart';
import 'entitlements.dart';

/// Play's obfuscated account id for [userId]: the lowercase hex SHA-256 of
/// the UTF-8 bytes of the lower-cased Supabase user id (the JWT `sub`), 64
/// characters (Play's maximum). The `billing` function computes the same
/// (`accountHash` in supabase/functions/billing/purchase.ts) and compares it
/// with the purchase's `obfuscatedExternalAccountId`, so a purchase can't be
/// claimed by another account, and Google never sees the raw user id.
String obfuscatedAccountId(String userId) =>
    sha256.convert(utf8.encode(userId.toLowerCase())).toString();

enum StoreOfferKind { monthly, yearly, tripPass }

/// A purchasable option as Play describes it: [price] is Play's localized,
/// formatted price for the user's country.
@immutable
class StoreOffer {
  const StoreOffer({
    required this.kind,
    required this.details,
    required this.price,
    this.priceMicros,
    this.currencyCode,
    this.billingPeriod,
    this.basePlanId,
    this.title,
    this.description,
  });

  final StoreOfferKind kind;
  final ProductDetails details;
  final String price;
  final int? priceMicros;
  final String? currencyCode;

  /// ISO 8601 period of a subscription, e.g. `P1M` or `P1Y`.
  final String? billingPeriod;
  final String? basePlanId;

  /// Play's product name and description (owner-written in Play Console).
  final String? title;
  final String? description;

  String get productId => details.id;
  bool get isSubscription => kind != StoreOfferKind.tripPass;
}

@immutable
class BillingState {
  const BillingState({
    this.supported = false,
    this.storeAvailable,
    this.loadingProducts = false,
    this.offers = const {},
    this.productsError,
    this.purchasing,
    this.verifying = false,
    this.restoring = false,
    this.pendingProductIds = const {},
  });

  /// Whether this build sells through Google Play (Android only: the server
  /// verifies Play purchases, not App Store ones).
  final bool supported;

  /// Whether Play Billing answered on this device; null until checked.
  final bool? storeAvailable;
  final bool loadingProducts;
  final Map<StoreOfferKind, StoreOffer> offers;

  /// User-facing reason the prices could not be loaded.
  final String? productsError;

  /// The option whose Play purchase sheet is open.
  final StoreOfferKind? purchasing;

  /// A purchase is being confirmed with the server.
  final bool verifying;
  final bool restoring;

  /// Products bought with a payment that hasn't cleared yet.
  final Set<String> pendingProductIds;

  bool get busy => purchasing != null || verifying || restoring;
  bool get hasPending => pendingProductIds.isNotEmpty;

  BillingState copyWith({
    bool? storeAvailable,
    bool? loadingProducts,
    Map<StoreOfferKind, StoreOffer>? offers,
    String? Function()? productsError,
    StoreOfferKind? Function()? purchasing,
    bool? verifying,
    bool? restoring,
    Set<String>? pendingProductIds,
  }) =>
      BillingState(
        supported: supported,
        storeAvailable: storeAvailable ?? this.storeAvailable,
        loadingProducts: loadingProducts ?? this.loadingProducts,
        offers: offers ?? this.offers,
        productsError: productsError == null ? this.productsError : productsError(),
        purchasing: purchasing == null ? this.purchasing : purchasing(),
        verifying: verifying ?? this.verifying,
        restoring: restoring ?? this.restoring,
        pendingProductIds: pendingProductIds ?? this.pendingProductIds,
      );
}

/// Something the user should hear about. [BillingService.events].
sealed class BillingEvent {
  const BillingEvent();
}

/// The server confirmed a purchase; [entitlements] is its answer.
class PurchaseVerifiedEvent extends BillingEvent {
  const PurchaseVerifiedEvent({
    required this.productId,
    required this.entitlements,
    required this.restored,
  });

  final String productId;
  final Entitlements entitlements;
  final bool restored;
}

/// Bought, but the payment hasn't cleared (e.g. cash or bank transfer).
class PurchasePendingEvent extends BillingEvent {
  const PurchasePendingEvent(this.productId);
  final String productId;
}

class PurchaseCanceledEvent extends BillingEvent {
  const PurchaseCanceledEvent();
}

/// The purchase didn't go through, or the server refused it for good.
class PurchaseFailedEvent extends BillingEvent {
  const PurchaseFailedEvent(this.message);
  final String message;
}

/// Bought, but not confirmed yet (offline, signed out, server busy); it is
/// retried automatically on the next sync.
class VerificationDeferredEvent extends BillingEvent {
  const VerificationDeferredEvent(this.message);
  final String message;
}

class RestoreFinishedEvent extends BillingEvent {
  const RestoreFinishedEvent({
    required this.verified,
    required this.rejected,
    required this.deferred,
    required this.pending,
    this.rejectionMessage,
  });

  final int verified;
  final int rejected;
  final int deferred;
  final int pending;

  /// The server's reason for the last refused purchase.
  final String? rejectionMessage;

  bool get foundNothing =>
      verified == 0 && rejected == 0 && deferred == 0 && pending == 0;
}

abstract final class BillingMessages {
  static const unsupported = "Purchases aren't available on this device.";
  static const offerUnavailable =
      "This option isn't available right now. Please try again later.";
  static const signIn = 'Sign in to continue.';
  static const signInToFinish = 'Sign in to finish your purchase.';
  static const couldNotStart =
      "Couldn't open Google Play. Please try again.";
  static const alreadyOwned =
      'You already own this. Tap "Restore purchases" to add it to your '
      'account.';
  static const billingUnavailable =
      "Google Play Billing isn't available on this device.";
  static const network =
      "Couldn't reach Google Play. Check your connection and try again.";
  static const failed = "The purchase didn't go through. Please try again.";
  static const pricesUnavailable =
      "Couldn't load prices from Google Play. Please try again.";
  static const restoreFailed =
      "Couldn't check your purchases with Google Play. Please try again.";
}

enum _VerifyOutcome { verified, deferred, rejected, skipped }

/// Google Play purchases for Travelino Pro and the Trip Pass.
///
/// Every purchased or restored token goes to the `billing` function, which
/// verifies it with Google, grants Pro, acknowledges it (and consumes a
/// Trip Pass). Only then is the purchase completed here; nothing is ever
/// consumed or granted on the device. A purchase the server couldn't
/// confirm yet stays unacknowledged and is retried by [syncPurchases].
class BillingService extends ChangeNotifier {
  BillingService({
    required InAppPurchasePlatform? store,
    required BillingApi api,
    required String? Function() currentUserId,
    Future<List<PurchaseDetails>> Function()? queryPastPurchases,
    @visibleForTesting
    this.flowResultGrace = const Duration(milliseconds: 800),
  })  : _store = store,
        _api = api,
        _currentUserId = currentUserId,
        _queryPastPurchases = queryPastPurchases,
        _state = BillingState(supported: store != null);

  /// Google Play on Android; unsupported elsewhere.
  factory BillingService.platform({
    required BillingApi api,
    required String? Function() currentUserId,
  }) {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return BillingService(store: null, api: api, currentUserId: currentUserId);
    }
    // First access registers the Play implementation and its addition.
    final iap = InAppPurchase.instance;
    final addition =
        iap.getPlatformAddition<InAppPurchaseAndroidPlatformAddition>();
    return BillingService(
      store: InAppPurchasePlatform.instance,
      api: api,
      currentUserId: currentUserId,
      queryPastPurchases: () async {
        final response = await addition.queryPastPurchases();
        final error = response.error;
        if (error != null) {
          debugPrint('[Billing] queryPastPurchases: ${error.code}');
          if (response.pastPurchases.isEmpty) {
            throw InAppPurchaseException(
              source: error.source,
              code: error.code,
              message: error.message,
            );
          }
        }
        return response.pastPurchases;
      },
    );
  }

  final InAppPurchasePlatform? _store;
  final BillingApi _api;
  final String? Function() _currentUserId;
  final Future<List<PurchaseDetails>> Function()? _queryPastPurchases;

  /// How long a refused launch waits for the store's own (more specific)
  /// error before reporting a generic one.
  final Duration flowResultGrace;

  final _events = StreamController<BillingEvent>.broadcast();
  StreamSubscription<List<PurchaseDetails>>? _purchaseSub;
  BillingState _state;
  Future<void>? _started;
  Future<void>? _syncing;
  bool _disposed = false;

  /// Tokens being verified right now.
  final _verifying = <String>{};

  /// Bought but not confirmed yet (retried by [syncPurchases]).
  final _deferred = <String, PurchaseDetails>{};

  /// Refused by the server for good this session (per user and token): not
  /// sent again for that user.
  final _rejected = <String>{};

  String _rejectionKey(String token) => '${_currentUserId()}|$token';

  /// Counts store-reported flow results, so a refused launch doesn't also
  /// show a generic error.
  int _flowResults = 0;

  BillingState get state => _state;
  Stream<BillingEvent> get events => _events.stream;
  bool get isSupported => _store != null;

  /// Subscribes to Play's purchase updates, loads the products and picks up
  /// purchases that weren't confirmed yet. Safe to call more than once.
  Future<void> start() => _started ??= _start();

  Future<void> _start() async {
    final store = _store;
    if (store == null) return;
    _purchaseSub = store.purchaseStream.listen(
      _onPurchases,
      onError: (Object e) =>
          debugPrint('[Billing] purchase stream error: ${e.runtimeType}'),
    );
    await loadProducts();
    await syncPurchases();
  }

  /// Loads prices from Play.
  Future<void> loadProducts() async {
    final store = _store;
    if (store == null || _state.loadingProducts) return;
    _set(_state.copyWith(loadingProducts: true, productsError: () => null));
    try {
      final available = await store.isAvailable();
      if (!available) {
        _set(_state.copyWith(
          storeAvailable: false,
          loadingProducts: false,
          productsError: () => BillingMessages.billingUnavailable,
        ));
        return;
      }
      final response = await store.queryProductDetails(BillingConfig.productIds);
      final offers = offersFrom(response.productDetails);
      if (response.notFoundIDs.isNotEmpty) {
        debugPrint('[Billing] not in Play Console: ${response.notFoundIDs}');
      }
      _set(_state.copyWith(
        storeAvailable: true,
        loadingProducts: false,
        offers: offers,
        productsError: () =>
            offers.isEmpty ? BillingMessages.pricesUnavailable : null,
      ));
    } catch (e) {
      debugPrint('[Billing] loading products failed: ${e.runtimeType}');
      _set(_state.copyWith(
        loadingProducts: false,
        productsError: () => BillingMessages.pricesUnavailable,
      ));
    }
  }

  /// The monthly / yearly base plans and the Trip Pass among [products].
  /// Only base plans (no developer offers) are sold, so the price shown is
  /// exactly what is charged.
  @visibleForTesting
  static Map<StoreOfferKind, StoreOffer> offersFrom(
    Iterable<ProductDetails> products,
  ) {
    final offers = <StoreOfferKind, StoreOffer>{};
    for (final product in products) {
      if (product.id == BillingConfig.tripPassId) {
        offers[StoreOfferKind.tripPass] = StoreOffer(
          kind: StoreOfferKind.tripPass,
          details: product,
          price: product.price,
          priceMicros: (product.rawPrice * 1000000).round(),
          currencyCode: product.currencyCode,
          title: product is GooglePlayProductDetails
              ? product.productDetails.name
              : product.title,
          description: product.description,
        );
        continue;
      }
      if (product.id != BillingConfig.proSubscriptionId ||
          product is! GooglePlayProductDetails) {
        continue;
      }
      final index = product.subscriptionIndex;
      final plans = product.productDetails.subscriptionOfferDetails;
      if (index == null || plans == null || index >= plans.length) continue;
      final plan = plans[index];
      if (plan.offerId != null || plan.pricingPhases.isEmpty) continue;
      final kind = switch (plan.basePlanId) {
        BillingConfig.monthlyBasePlanId => StoreOfferKind.monthly,
        BillingConfig.yearlyBasePlanId => StoreOfferKind.yearly,
        _ => null,
      };
      if (kind == null) continue;
      final recurring = plan.pricingPhases.last;
      offers[kind] = StoreOffer(
        kind: kind,
        details: product,
        price: recurring.formattedPrice,
        priceMicros: recurring.priceAmountMicros,
        currencyCode: recurring.priceCurrencyCode,
        billingPeriod: recurring.billingPeriod,
        basePlanId: plan.basePlanId,
        title: product.productDetails.name,
        description: product.description,
      );
    }
    return offers;
  }

  /// Opens Play's purchase sheet for [kind]. The result arrives on Play's
  /// purchase stream (then [events]).
  Future<void> buy(StoreOfferKind kind) async {
    final store = _store;
    if (store == null) return _fail(BillingMessages.unsupported);
    if (_state.purchasing != null || _state.restoring) return;
    final offer = _state.offers[kind];
    if (offer == null) return _fail(BillingMessages.offerUnavailable);
    final userId = _currentUserId();
    if (userId == null) return _fail(BillingMessages.signIn);

    final accountId = obfuscatedAccountId(userId);
    final details = offer.details;
    final PurchaseParam param = details is GooglePlayProductDetails
        ? GooglePlayPurchaseParam(
            productDetails: details,
            applicationUserName: accountId,
            offerToken: details.offerToken,
          )
        : PurchaseParam(productDetails: details, applicationUserName: accountId);

    _set(_state.copyWith(purchasing: () => kind));
    final resultsBefore = _flowResults;
    try {
      final launched = offer.isSubscription
          ? await store.buyNonConsumable(purchaseParam: param)
          // Never consumed here: the server consumes the pass once it has
          // granted it, so a pass it never saw can't be lost.
          : await store.buyConsumable(purchaseParam: param, autoConsume: false);
      if (launched) return;
      _set(_state.copyWith(purchasing: () => null));
      // Play usually reports why on the purchase stream as well.
      await Future<void>.delayed(flowResultGrace);
      if (!_disposed && _flowResults == resultsBefore) {
        _emit(const PurchaseFailedEvent(BillingMessages.couldNotStart));
      }
    } catch (e) {
      debugPrint('[Billing] launching the purchase failed: ${e.runtimeType}');
      _set(_state.copyWith(purchasing: () => null));
      _emit(PurchaseFailedEvent(storeErrorMessage(e)));
    }
  }

  /// Sends every purchase Play still has for this Google account to the
  /// server (which links it to the signed-in user if it's theirs).
  Future<void> restore() async {
    final store = _store;
    if (store == null) return _fail(BillingMessages.unsupported);
    if (_state.restoring || _state.purchasing != null) return;
    if (_currentUserId() == null) return _fail(BillingMessages.signIn);
    final query = _queryPastPurchases;
    _set(_state.copyWith(restoring: true));
    try {
      if (query == null) {
        // Results arrive on the purchase stream as `restored`.
        await store.restorePurchases(
          applicationUserName: obfuscatedAccountId(_currentUserId()!),
        );
        return;
      }
      var verified = 0, rejected = 0, deferred = 0, pending = 0;
      String? rejectionMessage;
      final pendingIds = <String>{};
      for (final purchase in await query()) {
        if (!_isOurs(purchase)) continue;
        if (_isStillPending(purchase)) {
          pending++;
          pendingIds.add(purchase.productID);
          continue;
        }
        _rejected.remove(_rejectionKey(_tokenOf(purchase)));
        final outcome = await _verify(
          purchase,
          restored: true,
          quiet: true,
          onRejected: (message) => rejectionMessage = message,
        );
        switch (outcome) {
          case _VerifyOutcome.verified:
            verified++;
          case _VerifyOutcome.rejected:
            rejected++;
          case _VerifyOutcome.deferred:
            deferred++;
          case _VerifyOutcome.skipped:
            break;
        }
      }
      _set(_state.copyWith(pendingProductIds: Set.unmodifiable(pendingIds)));
      _emit(RestoreFinishedEvent(
        verified: verified,
        rejected: rejected,
        deferred: deferred,
        pending: pending,
        rejectionMessage: rejectionMessage,
      ));
    } catch (e) {
      debugPrint('[Billing] restore failed: ${e.runtimeType}');
      _emit(const PurchaseFailedEvent(BillingMessages.restoreFailed));
    } finally {
      _set(_state.copyWith(restoring: false));
    }
  }

  /// Quietly confirms purchases the server hasn't acknowledged yet (bought
  /// while offline, pending payments that cleared, purchases made outside
  /// the app) and retries deferred ones. Run at start, on resume and after
  /// sign-in; Play refunds purchases left unacknowledged for 3 days.
  Future<void> syncPurchases() => _syncing ??= _sync().whenComplete(() {
        _syncing = null;
      });

  Future<void> _sync() async {
    if (_store == null || _currentUserId() == null) return;
    final retry = _deferred.values.toList();
    List<PurchaseDetails>? past;
    final query = _queryPastPurchases;
    if (query != null) {
      try {
        past = await query();
      } catch (e) {
        debugPrint('[Billing] checking purchases failed: ${e.runtimeType}');
      }
    }
    final seen = <String>{};
    for (final purchase in [...retry, ...?past]) {
      final token = _tokenOf(purchase);
      if (!_isOurs(purchase) || token.isEmpty || !seen.add(token)) continue;
      if (_rejected.contains(_rejectionKey(token))) continue;
      if (_isStillPending(purchase)) continue;
      // Acknowledged purchases are on record already. An owned Trip Pass
      // should have been consumed by the server, so it goes back to it.
      final needsServer = retry.contains(purchase) ||
          purchase.pendingCompletePurchase ||
          purchase.productID == BillingConfig.tripPassId;
      if (!needsServer) continue;
      await _verify(purchase, restored: false, quiet: true);
    }
    if (past != null) {
      _set(_state.copyWith(
        pendingProductIds: Set.unmodifiable({
          for (final p in past)
            if (_isOurs(p) && _isStillPending(p)) p.productID,
        }),
      ));
    }
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    for (final purchase in purchases) {
      await _handle(purchase);
    }
  }

  Future<void> _handle(PurchaseDetails purchase) async {
    final productId = purchase.productID;
    switch (purchase.status) {
      case PurchaseStatus.canceled:
        _flowEnded();
        _emit(const PurchaseCanceledEvent());
      case PurchaseStatus.error:
        _flowEnded();
        _emit(PurchaseFailedEvent(purchaseErrorMessage(purchase.error)));
      case PurchaseStatus.pending:
        _flowEnded();
        if (productId.isEmpty) return;
        _setPending(productId, true);
        _emit(PurchasePendingEvent(productId));
      case PurchaseStatus.purchased:
      case PurchaseStatus.restored:
        if (!_isOurs(purchase) || _tokenOf(purchase).isEmpty) {
          _flowEnded();
          return;
        }
        if (_isStillPending(purchase)) {
          _flowEnded();
          _setPending(productId, true);
          _emit(PurchasePendingEvent(productId));
          return;
        }
        _flowEnded(keepVerifying: true);
        await _verify(
          purchase,
          restored: purchase.status == PurchaseStatus.restored,
          quiet: false,
        );
    }
  }

  /// Sends [purchase] to the server, then completes it on success.
  Future<_VerifyOutcome> _verify(
    PurchaseDetails purchase, {
    required bool restored,
    required bool quiet,
    void Function(String message)? onRejected,
  }) async {
    final token = _tokenOf(purchase);
    if (!_verifying.add(token)) return _VerifyOutcome.skipped;
    final productId = purchase.productID;
    _set(_state.copyWith(verifying: true));
    try {
      if (_currentUserId() == null) {
        _deferred[token] = purchase;
        if (!quiet) {
          _emit(const VerificationDeferredEvent(BillingMessages.signInToFinish));
        }
        return _VerifyOutcome.deferred;
      }
      final entitlements = await _api.verify(
        productId: productId,
        purchaseToken: token,
        kind: BillingConfig.kindOf(productId),
      );
      _deferred.remove(token);
      _setPending(productId, false);
      await _complete(purchase);
      _emit(PurchaseVerifiedEvent(
        productId: productId,
        entitlements: entitlements,
        restored: restored,
      ));
      return _VerifyOutcome.verified;
    } on BillingVerifyException catch (e) {
      if (e.isRetryable) {
        _deferred[token] = purchase;
        if (!quiet) _emit(VerificationDeferredEvent(e.message));
        return _VerifyOutcome.deferred;
      }
      // Final: not completed, so Play refunds it if nobody else confirms it.
      debugPrint('[Billing] purchase refused: ${e.statusCode} ${e.reason}');
      _deferred.remove(token);
      _rejected.add(_rejectionKey(token));
      onRejected?.call(e.message);
      if (!quiet) _emit(PurchaseFailedEvent(e.message));
      return _VerifyOutcome.rejected;
    } catch (e) {
      debugPrint('[Billing] verify failed: ${e.runtimeType}');
      _deferred[token] = purchase;
      if (!quiet) {
        _emit(const VerificationDeferredEvent(
          BillingVerifyException.offlineMessage,
        ));
      }
      return _VerifyOutcome.deferred;
    } finally {
      _verifying.remove(token);
      _set(_state.copyWith(verifying: _verifying.isNotEmpty));
    }
  }

  /// Completes a server-confirmed purchase (the server has acknowledged it
  /// already; on Play this is then a no-op).
  Future<void> _complete(PurchaseDetails purchase) async {
    final store = _store;
    if (store == null || !purchase.pendingCompletePurchase) return;
    try {
      await store.completePurchase(purchase);
    } catch (e) {
      debugPrint('[Billing] completePurchase failed: ${e.runtimeType}');
    }
  }

  static String _tokenOf(PurchaseDetails purchase) =>
      purchase.verificationData.serverVerificationData;

  static bool _isOurs(PurchaseDetails purchase) =>
      BillingConfig.productIds.contains(purchase.productID);

  /// Play reports restored and queried purchases whose payment hasn't
  /// cleared with the purchase state `pending` (whatever [PurchaseStatus]).
  static bool _isStillPending(PurchaseDetails purchase) =>
      purchase.status == PurchaseStatus.pending ||
      (purchase is GooglePlayPurchaseDetails &&
          purchase.billingClientPurchase.purchaseState ==
              PurchaseStateWrapper.pending);

  /// User-facing text for a failed purchase flow.
  @visibleForTesting
  static String purchaseErrorMessage(IAPError? error) =>
      _messageFor('${error?.code ?? ''} ${error?.message ?? ''} '
          '${error?.details ?? ''}');

  /// User-facing text for an exception from the store plugin.
  @visibleForTesting
  static String storeErrorMessage(Object error) => _messageFor('$error');

  static String _messageFor(String raw) {
    if (raw.contains('itemAlreadyOwned')) return BillingMessages.alreadyOwned;
    if (raw.contains('billingUnavailable') ||
        raw.contains('featureNotSupported')) {
      return BillingMessages.billingUnavailable;
    }
    if (raw.contains('serviceUnavailable') ||
        raw.contains('serviceDisconnected') ||
        raw.contains('serviceTimeout') ||
        raw.contains('networkError')) {
      return BillingMessages.network;
    }
    if (raw.contains('itemUnavailable') || raw.contains('developerError')) {
      return BillingMessages.offerUnavailable;
    }
    return BillingMessages.failed;
  }

  void _flowEnded({bool keepVerifying = false}) {
    _flowResults++;
    if (_state.purchasing != null) {
      _set(_state.copyWith(
        purchasing: () => null,
        verifying: keepVerifying ? true : null,
      ));
    }
  }

  void _setPending(String productId, bool pending) {
    final current = _state.pendingProductIds;
    if (current.contains(productId) == pending) return;
    _set(_state.copyWith(
      pendingProductIds: Set.unmodifiable(
        pending ? {...current, productId} : ({...current}..remove(productId)),
      ),
    ));
  }

  void _fail(String message) => _emit(PurchaseFailedEvent(message));

  void _emit(BillingEvent event) {
    if (!_disposed) _events.add(event);
  }

  void _set(BillingState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _purchaseSub?.cancel();
    _events.close();
    super.dispose();
  }
}
