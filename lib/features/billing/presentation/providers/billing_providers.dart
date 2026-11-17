import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/services/geocoding_service.dart';
import '../../../../core/services/supabase_service.dart';
import '../../../auth/presentation/providers/auth_providers.dart';
import '../../billing_config.dart';
import '../../data/ads_service.dart';
import '../../data/affiliate_partners.dart';
import '../../data/billing_repository.dart';
import '../../data/billing_service.dart';
import '../../data/entitlements.dart';

/// The signed-in user's id (null when signed out). Entitlements, quotas and
/// purchases follow it.
final billingUserIdProvider = Provider<String?>(
  (ref) => ref.watch(currentUserProvider.select((user) => user?.id)),
);

final billingRepositoryProvider = Provider<BillingRepository>(
  (ref) => BillingRepository.supabase(ref.watch(supabaseClientProvider)),
);

final billingApiProvider = Provider<BillingApi>((ref) => BillingApi());

/// `my_entitlements()`: whether the user is Pro. Reloads on sign-in /
/// sign-out; refreshed after purchases and when the app resumes. The server
/// decides; nothing on the device turns Pro on.
final entitlementsProvider =
    AsyncNotifierProvider<EntitlementsNotifier, Entitlements>(
  EntitlementsNotifier.new,
);

class EntitlementsNotifier extends AsyncNotifier<Entitlements> {
  @override
  Future<Entitlements> build() async {
    final userId = ref.watch(billingUserIdProvider);
    if (userId == null) return Entitlements.free;
    return ref.watch(billingRepositoryProvider).fetchEntitlements();
  }

  /// Re-reads `my_entitlements()`. A failed refresh keeps the last value.
  Future<void> refresh() async {
    final userId = ref.read(billingUserIdProvider);
    if (userId == null) {
      state = const AsyncData(Entitlements.free);
      return;
    }
    final next = await AsyncValue.guard(
      () => ref.read(billingRepositoryProvider).fetchEntitlements(),
    );
    // Signed out or switched accounts meanwhile: that answer is stale.
    if (ref.read(billingUserIdProvider) != userId) return;
    if (next.hasError) {
      debugPrint('[Billing] entitlements refresh failed: ${next.error.runtimeType}');
      if (state.hasValue) return;
    }
    state = next;
  }

  /// The server's answer to a purchase (`billing/verify`).
  void setFromServer(Entitlements entitlements) {
    if (ref.read(billingUserIdProvider) == null) return;
    state = AsyncData(entitlements);
  }
}

/// `my_quota_status()`: today's usage and limits per bucket.
final quotaStatusProvider =
    AsyncNotifierProvider<QuotaStatusNotifier, QuotaStatus>(
  QuotaStatusNotifier.new,
);

class QuotaStatusNotifier extends AsyncNotifier<QuotaStatus> {
  @override
  Future<QuotaStatus> build() async {
    final userId = ref.watch(billingUserIdProvider);
    if (userId == null) return QuotaStatus.empty;
    return ref.watch(billingRepositoryProvider).fetchQuotaStatus();
  }

  /// Re-reads `my_quota_status()` and returns it (the last value when the
  /// refresh fails).
  Future<QuotaStatus?> refresh() async {
    final userId = ref.read(billingUserIdProvider);
    if (userId == null) {
      state = const AsyncData(QuotaStatus.empty);
      return QuotaStatus.empty;
    }
    final next = await AsyncValue.guard(
      () => ref.read(billingRepositoryProvider).fetchQuotaStatus(),
    );
    if (ref.read(billingUserIdProvider) != userId) return null;
    if (next.hasError) {
      debugPrint('[Billing] quota refresh failed: ${next.error.runtimeType}');
      if (state.hasValue) return state.valueOrNull;
    }
    state = next;
    return next.valueOrNull;
  }
}

/// Play purchases. Started by MonetizationScope (main.dart).
final billingServiceProvider = ChangeNotifierProvider<BillingService>((ref) {
  final service = BillingService.platform(
    api: ref.watch(billingApiProvider),
    currentUserId: () => ref.read(billingUserIdProvider),
  );
  final sub = service.events.listen((event) {
    switch (event) {
      case PurchaseVerifiedEvent(:final entitlements):
        ref.read(entitlementsProvider.notifier).setFromServer(entitlements);
        ref.read(quotaStatusProvider.notifier).refresh();
      case RestoreFinishedEvent():
        ref.read(entitlementsProvider.notifier).refresh();
        ref.read(quotaStatusProvider.notifier).refresh();
      default:
        break;
    }
  });
  ref.onDispose(sub.cancel);
  return service;
});

/// UMP consent (GDPR / US state messages). Gathered once per launch by
/// MonetizationScope.
final adsConsentProvider = ChangeNotifierProvider<AdsConsent>(
  (ref) => AdsConsent(),
);

final rewardedAdsProvider = Provider<RewardedAds>(
  (ref) => RewardedAds(
    consent: ref.watch(adsConsentProvider.notifier),
    adUnitId: () => AdsConfig.rewardedAdUnitId(
      env: dotenv.isInitialized ? dotenv.env : const {},
    ),
  ),
);

final affiliateRepositoryProvider = Provider<AffiliateRepository>(
  (ref) => AffiliateRepository.supabase(ref.watch(supabaseClientProvider)),
);

/// The enabled affiliate partners (empty when none, or on error: links are
/// then simply not shown). Kept for the session once loaded; a failed load
/// is tried again the next time a plan is opened.
final affiliatePartnersProvider =
    FutureProvider.autoDispose<List<AffiliatePartner>>((ref) async {
  if (ref.watch(billingUserIdProvider) == null) return const [];
  try {
    final partners =
        await ref.watch(affiliateRepositoryProvider).enabledPartners();
    ref.keepAlive();
    return partners;
  } catch (e) {
    debugPrint('[Affiliate] loading partners failed: ${e.runtimeType}');
    return const [];
  }
});

/// ISO country code at a trip's destination, for partners limited to some
/// countries (only asked for when such a partner exists; GeocodingService
/// caches the answer). Null when unknown.
final destinationCountryProvider = FutureProvider.autoDispose
    .family<String?, ({double lat, double lng})>((ref, at) async {
  try {
    return await ref
        .watch(geocodingServiceProvider)
        .countryCodeForCoordinates(at.lat, at.lng);
  } catch (_) {
    return null;
  }
});
