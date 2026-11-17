import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../../../core/services/analytics.dart';
import '../../../../core/services/api_proxy.dart';
import '../../../../core/ui/widgets/app_toast.dart';
import '../../../../core/ui/widgets/privacy_settings_tiles.dart';
import '../../billing_config.dart';
import '../../data/ads_service.dart';
import '../../data/billing_service.dart';
import '../../data/entitlements.dart';
import '../providers/billing_providers.dart';
import 'quota_sheet.dart';

/// App-wide monetization plumbing, mounted once in MaterialApp.router's
/// builder (main.dart):
/// - starts Play billing and confirms unacknowledged purchases on start,
///   resume and sign-in; shows purchase results as toasts;
/// - refreshes entitlements and quotas when the app resumes;
/// - runs the UMP consent step once per launch, then asks for the analytics
///   opt-in where consent is required;
/// - shows the upgrade sheet (or the plain limit message) when the API
///   proxy reports a daily quota refusal, never more than one at a time.
///
/// It sits above the Router, so sheets and toasts use [navigatorKey]
/// (GoRouter's root navigator) and navigation goes through [openPaywall].
class MonetizationScope extends ConsumerStatefulWidget {
  const MonetizationScope({
    super.key,
    required this.navigatorKey,
    required this.openPaywall,
    required this.child,
    this.quotaEvents,
  });

  final GlobalKey<NavigatorState> navigatorKey;

  /// Opens the Travelino Pro screen (from the upgrade sheet).
  final void Function(String source) openPaywall;

  /// Defaults to [ApiProxy.quotaExceeded].
  final Stream<ApiQuotaExceededException>? quotaEvents;

  final Widget child;

  @override
  ConsumerState<MonetizationScope> createState() => _MonetizationScopeState();
}

class _MonetizationScopeState extends ConsumerState<MonetizationScope>
    with WidgetsBindingObserver {
  StreamSubscription<ApiQuotaExceededException>? _quotaSub;
  StreamSubscription<BillingEvent>? _billingSub;
  late final QuotaPromptController _quotaPrompts;
  late final BillingService _billing;
  DateTime? _lastResumeRefresh;
  static const _resumeRefreshInterval = Duration(minutes: 1);
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _billing = ref.read(billingServiceProvider);
    _billingSub = _billing.events.listen(_onBillingEvent);
    _quotaPrompts = QuotaPromptController(
      isPro: _isPro,
      quotaFor: _freshQuota,
      adsAvailable: () => ref.read(rewardedAdsProvider).configured,
      canUpgrade: () => _billing.isSupported,
      present: _presentQuotaPrompt,
    );
    _quotaSub = (widget.quotaEvents ?? ApiProxy.quotaExceeded).listen((e) {
      if (_foreground && mounted) _quotaPrompts.handle(e);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_billing.start());
      unawaited(_runConsentStep());
    });
  }

  /// A context inside one of the root navigator Overlay's entries, so
  /// sheets, dialogs and toasts (Overlay.of only resolves from inside an
  /// entry) all work from here, above the Router.
  BuildContext? get _overlayContext {
    final overlay = widget.navigatorKey.currentState?.overlay;
    if (overlay == null || !overlay.mounted) return null;
    Element? inside;
    void visit(Element element) {
      if (inside != null) return;
      if (Overlay.maybeOf(element) == overlay) {
        inside = element;
        return;
      }
      element.visitChildElements(visit);
    }

    overlay.context.visitChildElements(visit);
    return inside;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (state != AppLifecycleState.resumed) return;
    final now = DateTime.now();
    final last = _lastResumeRefresh;
    if (last != null && now.difference(last) < _resumeRefreshInterval) return;
    _lastResumeRefresh = now;
    if (ref.read(billingUserIdProvider) == null) return;
    // Only what something has read already; the rest loads when needed.
    if (ref.exists(entitlementsProvider)) {
      ref.read(entitlementsProvider.notifier).refresh();
    }
    if (ref.exists(quotaStatusProvider)) {
      ref.read(quotaStatusProvider.notifier).refresh();
    }
    unawaited(_billing.syncPurchases());
  }

  /// UMP consent (shows Google's form where required), then the one-time
  /// analytics choice where consent is required (GDPR regions).
  Future<void> _runConsentStep() async {
    try {
      await ref.read(adsConsentProvider).gather();
      if (!mounted || !await Analytics.needsConsentPrompt()) return;
      final context = _overlayContext;
      if (context == null || !context.mounted) return;
      final granted = await showAnalyticsConsentDialog(context);
      if (granted != null) await Analytics.setConsent(granted);
    } catch (e) {
      debugPrint('[Consent] consent step failed: ${e.runtimeType}');
    }
  }

  Future<bool?> _isPro() async {
    final known = ref.read(entitlementsProvider).valueOrNull;
    if (known != null) return known.isPro;
    final entitlements = await ref.read(entitlementsProvider.future);
    return entitlements.isPro;
  }

  Future<BucketQuota?> _freshQuota(String bucket) async {
    final status = await ref.read(quotaStatusProvider.notifier).refresh();
    return status?[bucket];
  }

  Future<void> _presentQuotaPrompt(QuotaPrompt prompt) async {
    final context = _overlayContext;
    if (context == null || !context.mounted) return;
    unawaited(Analytics.quotaSheetShown(
      bucket: prompt.bucket,
      scope: prompt.scope,
      variant: prompt.variant.name,
    ));
    final action = await showQuotaSheet(context, prompt);
    if (!mounted) return;
    switch (action) {
      case QuotaSheetAction.upgrade:
        widget.openPaywall('quota_sheet');
      case QuotaSheetAction.watchAd:
        await _watchAdForExtraPlan();
      case null:
        break;
    }
  }

  /// Shows a rewarded ad; the server adds the unit when AdMob's SSV
  /// callback arrives, so the quota is re-read a few times afterwards.
  Future<void> _watchAdForExtraPlan() async {
    final userId = ref.read(billingUserIdProvider);
    if (userId == null) return;
    _toast((c) => c.showInfoToast('Loading an ad…'));
    final before =
        ref.read(quotaStatusProvider).valueOrNull?[AdsConfig.bonusBucket]?.bonus ?? 0;
    final result =
        await ref.read(rewardedAdsProvider).showForBonus(userId: userId);
    unawaited(Analytics.rewardedAdFinished(result: result.name));
    if (!mounted) return;
    switch (result) {
      case RewardedAdResult.rewarded:
        _toast((c) => c.showInfoToast('Thanks! Adding your extra plan…'));
        for (final wait in const [2, 3, 5, 8]) {
          await Future<void>.delayed(Duration(seconds: wait));
          if (!mounted) return;
          final status = await ref.read(quotaStatusProvider.notifier).refresh();
          final bonus = status?[AdsConfig.bonusBucket]?.bonus ?? 0;
          if (bonus > before) {
            _toast((c) => c.showSuccessToast(
                  "You've got 1 more AI trip plan today. Try again now.",
                ));
            return;
          }
        }
        _toast((c) => c.showInfoToast(
              'Your extra plan will be ready in a moment.',
            ));
      case RewardedAdResult.dismissed:
        _toast((c) => c.showInfoToast(
              'Watch the whole ad to get your extra plan.',
            ));
      case RewardedAdResult.notAllowed:
        _toast((c) => c.showInfoToast(
              "Ads can't be shown with your current privacy choices.",
            ));
      case RewardedAdResult.unavailable:
      case RewardedAdResult.failed:
        _toast((c) => c.showErrorToast(
              'No ad is available right now. Please try again later.',
            ));
    }
  }

  void _onBillingEvent(BillingEvent event) {
    switch (event) {
      case PurchaseVerifiedEvent(:final entitlements, :final productId, :final restored):
        unawaited(Analytics.purchaseVerified(
          productId: productId,
          restored: restored,
        ));
        if (!entitlements.isPro) return;
        final until = entitlements.expiresAt;
        _toast((c) => c.showSuccessToast(
              entitlements.isTripPass && until != null
                  ? 'Trip Pass active until ${DateFormat.MMMd().add_jm().format(until)}.'
                  : 'Travelino Pro is active. Enjoy!',
            ));
      case PurchasePendingEvent():
        _toast((c) => c.showInfoToast(
              'Payment pending. Pro turns on as soon as Google Play confirms it.',
            ));
      case PurchaseFailedEvent(:final message):
        _toast((c) => c.showErrorToast(message));
      case VerificationDeferredEvent(:final message):
        _toast((c) => c.showInfoToast(message));
      case PurchaseCanceledEvent():
        break;
      case RestoreFinishedEvent():
        if (event.foundNothing) {
          _toast((c) => c.showInfoToast(
                'No purchases found for this Google account.',
              ));
        } else if (event.verified > 0) {
          _toast((c) => c.showSuccessToast('Your purchases are restored.'));
        } else if (event.rejected > 0) {
          _toast((c) => c.showErrorToast(
                event.rejectionMessage ??
                    'That purchase belongs to a different Travelino account.',
              ));
        } else if (event.pending > 0) {
          _toast((c) => c.showInfoToast(
                'Your payment is still pending with Google Play.',
              ));
        } else {
          _toast((c) => c.showInfoToast(
                "We couldn't confirm your purchases yet. We'll try again automatically.",
              ));
        }
    }
  }

  void _toast(void Function(BuildContext context) show) {
    final context = _overlayContext;
    if (context != null && context.mounted) show(context);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _quotaSub?.cancel();
    _billingSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Confirm purchases waiting for this account once it signs in.
    ref.listen<String?>(billingUserIdProvider, (previous, next) {
      if (next != null && next != previous) unawaited(_billing.syncPurchases());
    });
    return widget.child;
  }
}
