import 'dart:async';

import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:in_app_purchase_android/billing_client_wrappers.dart';
import 'package:in_app_purchase_android/in_app_purchase_android.dart';
import 'package:in_app_purchase_platform_interface/in_app_purchase_platform_interface.dart';
import 'package:travelino/features/billing/data/ads_service.dart';
import 'package:travelino/features/billing/data/billing_repository.dart';
import 'package:travelino/features/billing/data/entitlements.dart';

/// A Play store in memory: records every call, and purchases are pushed
/// with [emit].
class FakeStorePlatform extends InAppPurchasePlatform {
  final _purchases = StreamController<List<PurchaseDetails>>.broadcast();

  bool available = true;
  bool launchResult = true;
  Object? launchError;
  List<ProductDetails> products = [];
  final nonConsumableBuys = <PurchaseParam>[];
  final consumableBuys = <({PurchaseParam param, bool autoConsume})>[];
  final completed = <PurchaseDetails>[];
  final restoreCalls = <String?>[];

  /// Shared with [FakeBillingApi.log] to check the order of calls.
  List<String>? log;

  void emit(List<PurchaseDetails> purchases) => _purchases.add(purchases);

  @override
  Stream<List<PurchaseDetails>> get purchaseStream => _purchases.stream;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<ProductDetailsResponse> queryProductDetails(Set<String> identifiers) async {
    final found = products.where((p) => identifiers.contains(p.id)).toList();
    return ProductDetailsResponse(
      productDetails: found,
      notFoundIDs: identifiers.difference(found.map((p) => p.id).toSet()).toList(),
    );
  }

  @override
  Future<bool> buyNonConsumable({required PurchaseParam purchaseParam}) async {
    nonConsumableBuys.add(purchaseParam);
    if (launchError != null) throw launchError!;
    return launchResult;
  }

  @override
  Future<bool> buyConsumable({
    required PurchaseParam purchaseParam,
    bool autoConsume = true,
  }) async {
    consumableBuys.add((param: purchaseParam, autoConsume: autoConsume));
    if (launchError != null) throw launchError!;
    return launchResult;
  }

  @override
  Future<void> completePurchase(PurchaseDetails purchase) async {
    log?.add('complete:${purchase.verificationData.serverVerificationData}');
    completed.add(purchase);
  }

  @override
  Future<void> restorePurchases({String? applicationUserName}) async {
    restoreCalls.add(applicationUserName);
  }
}

PricingPhaseWrapper phase(String price, int micros, String period,
        {String currency = 'EUR'}) =>
    PricingPhaseWrapper(
      billingCycleCount: 0,
      billingPeriod: period,
      formattedPrice: price,
      priceAmountMicros: micros,
      priceCurrencyCode: currency,
      recurrenceMode: RecurrenceMode.infiniteRecurring,
    );

/// travelino_pro with monthly + yearly base plans (and, optionally, a trial
/// offer on monthly, which the app must not sell), one entry per offer like
/// Play returns them.
List<GooglePlayProductDetails> proSubscription({
  bool withTrialOffer = false,
  String currency = 'EUR',
}) =>
    GooglePlayProductDetails.fromProductDetails(
      ProductDetailsWrapper(
        productId: 'travelino_pro',
        productType: ProductType.subs,
        title: 'Travelino Pro (Travelino)',
        name: 'Travelino Pro',
        description: 'More AI trip plans every day',
        subscriptionOfferDetails: [
          if (withTrialOffer)
            SubscriptionOfferDetailsWrapper(
              basePlanId: 'monthly',
              offerId: 'free-trial',
              offerTags: const [],
              offerIdToken: 'offer-token-trial',
              pricingPhases: [
                phase('Free', 0, 'P1W', currency: currency),
                phase('€4.99', 4990000, 'P1M', currency: currency),
              ],
            ),
          SubscriptionOfferDetailsWrapper(
            basePlanId: 'monthly',
            offerTags: const [],
            offerIdToken: 'offer-token-monthly',
            pricingPhases: [phase('€4.99', 4990000, 'P1M', currency: currency)],
          ),
          SubscriptionOfferDetailsWrapper(
            basePlanId: 'yearly',
            offerTags: const [],
            offerIdToken: 'offer-token-yearly',
            pricingPhases: [phase('€29.99', 29990000, 'P1Y', currency: currency)],
          ),
        ],
      ),
    );

GooglePlayProductDetails tripPass({String description = 'Pro limits for 7 days'}) =>
    GooglePlayProductDetails.fromProductDetails(
      ProductDetailsWrapper(
        productId: 'trip_pass',
        productType: ProductType.inapp,
        title: 'Trip Pass (Travelino)',
        name: 'Trip Pass',
        description: description,
        oneTimePurchaseOfferDetails: const OneTimePurchaseOfferDetailsWrapper(
          formattedPrice: '€1.99',
          priceAmountMicros: 1990000,
          priceCurrencyCode: 'EUR',
        ),
      ),
    ).single;

/// A Play purchase as the plugin delivers it.
GooglePlayPurchaseDetails playPurchase({
  required String productId,
  String token = 'token-1',
  PurchaseStateWrapper state = PurchaseStateWrapper.purchased,
  bool acknowledged = false,
  PurchaseStatus? status,
}) {
  final details = GooglePlayPurchaseDetails.fromPurchase(
    PurchaseWrapper(
      orderId: 'GPA.0000-0000',
      packageName: 'com.travelino.travelino',
      purchaseTime: 1700000000000,
      purchaseToken: token,
      signature: 'signature',
      products: [productId],
      isAutoRenewing: true,
      originalJson: '{}',
      isAcknowledged: acknowledged,
      purchaseState: state,
    ),
  ).single;
  if (status != null) details.status = status;
  return details;
}

/// An empty flow result (canceled / failed with no purchase), as the
/// plugin reports it.
PurchaseDetails flowResult(PurchaseStatus status, {String message = ''}) =>
    PurchaseDetails(
      purchaseID: '',
      productID: '',
      status: status,
      transactionDate: null,
      verificationData: PurchaseVerificationData(
        localVerificationData: '',
        serverVerificationData: '',
        source: 'google_play',
      ),
    )..error = status == PurchaseStatus.error
        ? IAPError(source: 'google_play', code: 'purchase_error', message: message)
        : null;

/// `billing/verify` in memory.
class FakeBillingApi implements BillingApi {
  final calls = <({String productId, String token, String kind})>[];
  List<String>? log;

  /// Answers in order; the last one repeats.
  final answers = <Object>[
    const Entitlements(isPro: true, source: 'subscription', autoRenewing: true),
  ];

  @override
  Duration get timeout => const Duration(seconds: 30);

  @override
  Future<Entitlements> verify({
    required String productId,
    required String purchaseToken,
    required String kind,
  }) async {
    calls.add((productId: productId, token: purchaseToken, kind: kind));
    log?.add('verify:$purchaseToken');
    final answer = answers.length > 1 ? answers.removeAt(0) : answers.single;
    if (answer is Exception) throw answer;
    return answer as Entitlements;
  }
}

class FakeConsentGateway implements ConsentGateway {
  FakeConsentGateway({
    this.supported = true,
    this.status = ConsentStatus.notRequired,
    this.canRequest = true,
    this.privacyRequired = false,
    this.updateError,
  });

  @override
  final bool supported;
  ConsentStatus status;
  bool canRequest;
  bool privacyRequired;
  FormError? updateError;

  /// Applied when the consent form is shown.
  ConsentStatus? statusAfterForm;
  int updates = 0;
  int formsShown = 0;
  int privacyFormsShown = 0;
  final parameters = <ConsentRequestParameters>[];

  @override
  Future<FormError?> requestUpdate(ConsentRequestParameters p) async {
    updates++;
    parameters.add(p);
    return updateError;
  }

  @override
  Future<FormError?> loadAndShowFormIfRequired() async {
    formsShown++;
    if (statusAfterForm != null) status = statusAfterForm!;
    return null;
  }

  @override
  Future<FormError?> showPrivacyOptionsForm() async {
    privacyFormsShown++;
    return null;
  }

  @override
  Future<ConsentStatus> consentStatus() async => status;

  @override
  Future<bool> canRequestAds() async => canRequest;

  @override
  Future<bool> privacyOptionsRequired() async => privacyRequired;
}

class FakeRewardedAd implements RewardedAdHandle {
  FakeRewardedAd({this.earns = true});

  final bool earns;
  ServerSideVerificationOptions? options;
  bool shown = false;
  bool disposed = false;

  @override
  Future<void> setServerSideOptions(ServerSideVerificationOptions o) async {
    options = o;
  }

  @override
  Future<bool> show() async {
    shown = true;
    return earns;
  }

  @override
  void dispose() => disposed = true;
}
