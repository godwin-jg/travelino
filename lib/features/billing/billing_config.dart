import 'package:flutter/foundation.dart';

/// Store products and the settings around them: the ONE place in the app
/// that names them. The ids must match the products the owner creates in
/// Play Console and the `billing` Edge Function's product list (see
/// docs/monetization.md). Prices are never set here: they always come from
/// Play's localized product details.
abstract final class BillingConfig {
  /// Auto-renewing subscription with the base plans below.
  static const proSubscriptionId = 'travelino_pro';
  static const monthlyBasePlanId = 'monthly';
  static const yearlyBasePlanId = 'yearly';

  /// One-time consumable: Pro limits for [tripPassDays] days. The server
  /// grants it and consumes the purchase; the app never consumes it.
  static const tripPassId = 'trip_pass';

  /// Only for copy when Play's product description is empty. The server
  /// setting `trip_pass_days` decides the real length.
  static const tripPassDays = 7;

  static const productIds = {proSubscriptionId, tripPassId};

  /// The `kind` the `billing/verify` route expects for [productId].
  static String kindOf(String productId) =>
      productId == proSubscriptionId ? 'subscription' : 'one_time';

  /// Must equal `applicationId` in android/app/build.gradle.kts (a test
  /// checks it).
  static const androidPackageName = 'com.travelino.travelino';

  /// Edge Function that verifies purchases (`POST /verify`).
  static const billingFunction = 'billing';

  /// Play's subscription center for [productId], or the list of all
  /// subscriptions when null.
  static Uri manageSubscriptionsUri({String? productId}) => Uri.https(
        'play.google.com',
        '/store/account/subscriptions',
        productId == null
            ? null
            : {'sku': productId, 'package': androidPackageName},
      );

  static final termsUri = Uri.parse('https://travelino.app/terms');
  static final privacyUri = Uri.parse('https://travelino.app/privacy');
}

/// AdMob settings. Ad unit ids are public values read from `.env`
/// (ADMOB_REWARDED_AD_UNIT_ID_ANDROID / _IOS). Debug builds fall back to
/// Google's official demo ad units; release and profile builds never show
/// test ads (no id, or a demo id, means no rewarded ads).
abstract final class AdsConfig {
  /// Google's demo rewarded ad units
  /// (developers.google.com/admob/android/test-ads, /ios/test-ads).
  static const testRewardedAndroid = 'ca-app-pub-3940256099942544/5224354917';
  static const testRewardedIos = 'ca-app-pub-3940256099942544/1712485313';

  /// Google's sample AdMob app ids (the build files use them as debug
  /// defaults for the manifest / Info.plist).
  static const testAppIdAndroid = 'ca-app-pub-3940256099942544~3347511713';
  static const testAppIdIos = 'ca-app-pub-3940256099942544~1458002511';

  static const _testPublisher = 'ca-app-pub-3940256099942544';

  /// The bucket a verified reward adds a unit to (server side, via SSV).
  static const bonusBucket = 'ai_plans';

  /// Most rewards per user per UTC day when my_quota_status() doesn't say.
  static const defaultDailyBonusCap = 3;

  /// The rewarded ad unit for [platform], or null when rewarded ads are off
  /// on this build.
  static String? rewardedAdUnitId({
    required Map<String, String> env,
    TargetPlatform? platform,
    bool release = !kDebugMode,
  }) {
    final target = platform ?? defaultTargetPlatform;
    final String key;
    final String testId;
    switch (target) {
      case TargetPlatform.android:
        key = 'ADMOB_REWARDED_AD_UNIT_ID_ANDROID';
        testId = testRewardedAndroid;
      case TargetPlatform.iOS:
        key = 'ADMOB_REWARDED_AD_UNIT_ID_IOS';
        testId = testRewardedIos;
      default:
        return null;
    }
    final configured = env[key]?.trim() ?? '';
    if (release) {
      // Never ship Google's demo units (or nothing) as the real thing.
      if (configured.isEmpty || configured.startsWith(_testPublisher)) {
        return null;
      }
      return configured;
    }
    return configured.isEmpty ? testId : configured;
  }
}
