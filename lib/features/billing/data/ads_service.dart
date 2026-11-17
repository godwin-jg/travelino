import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import '../../../core/services/analytics.dart';
import '../billing_config.dart';

/// The UMP SDK calls [AdsConsent] needs (faked in tests).
abstract class ConsentGateway {
  /// Whether this platform has the UMP SDK (Android and iOS).
  bool get supported;

  /// Requests the latest consent information; null on success.
  Future<FormError?> requestUpdate(ConsentRequestParameters parameters);

  /// Shows the consent form when one is required; null on success.
  Future<FormError?> loadAndShowFormIfRequired();

  Future<FormError?> showPrivacyOptionsForm();
  Future<ConsentStatus> consentStatus();
  Future<bool> canRequestAds();
  Future<bool> privacyOptionsRequired();
}

class PlatformConsentGateway implements ConsentGateway {
  const PlatformConsentGateway();

  @override
  bool get supported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  @override
  Future<FormError?> requestUpdate(ConsentRequestParameters parameters) {
    final done = Completer<FormError?>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      parameters,
      () {
        if (!done.isCompleted) done.complete(null);
      },
      (error) {
        if (!done.isCompleted) done.complete(error);
      },
    );
    return done.future;
  }

  @override
  Future<FormError?> loadAndShowFormIfRequired() {
    final done = Completer<FormError?>();
    ConsentForm.loadAndShowConsentFormIfRequired((error) {
      if (!done.isCompleted) done.complete(error);
    });
    return done.future;
  }

  @override
  Future<FormError?> showPrivacyOptionsForm() {
    final done = Completer<FormError?>();
    ConsentForm.showPrivacyOptionsForm((error) {
      if (!done.isCompleted) done.complete(error);
    });
    return done.future;
  }

  @override
  Future<ConsentStatus> consentStatus() =>
      ConsentInformation.instance.getConsentStatus();

  @override
  Future<bool> canRequestAds() => ConsentInformation.instance.canRequestAds();

  @override
  Future<bool> privacyOptionsRequired() async =>
      await ConsentInformation.instance.getPrivacyOptionsRequirementStatus() ==
      PrivacyOptionsRequirementStatus.required;
}

@immutable
class AdsConsentState {
  const AdsConsentState({
    this.gathered = false,
    this.status = ConsentStatus.unknown,
    this.canRequestAds = false,
    this.privacyOptionsRequired = false,
  });

  /// Consent information was requested this launch (successfully or not).
  final bool gathered;
  final ConsentStatus status;

  /// Whether ads may be requested (UMP's verdict, including consent cached
  /// from an earlier launch when this launch's update failed).
  final bool canRequestAds;

  /// Whether a "Privacy options" entry must be offered (GDPR and US state
  /// regulation messages).
  final bool privacyOptionsRequired;
}

/// Ad consent through Google's UMP SDK. The messages themselves (GDPR for
/// the EEA, UK and Switzerland; US state regulations) are configured in
/// AdMob → Privacy & messaging; the SDK shows whichever applies. Consent
/// information is requested on every launch, the form is shown when
/// required, and ads are only requested when UMP allows it. The result also
/// tells [Analytics] whether this is a consent region.
class AdsConsent extends ChangeNotifier {
  AdsConsent({
    ConsentGateway gateway = const PlatformConsentGateway(),
    ConsentRequestParameters Function()? parameters,
    Future<void> Function(UmpConsentSignal signal)? onSignal,
    this.updateTimeout = const Duration(seconds: 15),
  })  : _gateway = gateway,
        _parameters = parameters ?? debugRequestParameters,
        _onSignal = onSignal ?? Analytics.recordUmpSignal;

  final ConsentGateway _gateway;
  final ConsentRequestParameters Function() _parameters;
  final Future<void> Function(UmpConsentSignal signal) _onSignal;
  final Duration updateTimeout;

  AdsConsentState _state = const AdsConsentState();
  AdsConsentState get state => _state;
  Future<FormError?>? _update;
  Future<void>? _gathering;
  bool _disposed = false;

  bool get supported => _gateway.supported;

  /// Requests the latest consent information (UMP needs this on every
  /// launch) and reports the result to [Analytics]. Runs once per launch;
  /// main() starts it early so analytics knows the region before runApp.
  /// Completes with null on success.
  Future<FormError?> updateConsentInfo() => _update ??= _requestUpdate();

  Future<FormError?> _requestUpdate() async {
    if (!_gateway.supported) return null;
    FormError? error;
    try {
      error = await _gateway
          .requestUpdate(_parameters())
          .timeout(updateTimeout,
              onTimeout: () => FormError(errorCode: 0, message: 'timeout'));
    } catch (e) {
      error = FormError(errorCode: 0, message: '${e.runtimeType}');
    }
    if (error != null) {
      // UMP then falls back to the consent from the previous launch.
      debugPrint('[Ads] consent info update failed: ${error.errorCode}');
    }
    await _refresh();
    await _signal(updated: error == null);
    return error;
  }

  /// Requests consent info and shows the consent form if required. Runs
  /// once per launch; later calls wait for the same run.
  Future<void> gather() => _gathering ??= _gather();

  Future<void> _gather() async {
    if (!_gateway.supported) {
      _set(const AdsConsentState(gathered: true));
      return;
    }
    final error = await updateConsentInfo();
    if (error == null) {
      try {
        final formError = await _gateway.loadAndShowFormIfRequired();
        if (formError != null) {
          debugPrint('[Ads] consent form error: ${formError.errorCode}');
        }
      } catch (e) {
        debugPrint('[Ads] consent form failed: ${e.runtimeType}');
      }
    }
    await _refresh(gathered: true);
    await _signal(updated: error == null);
  }

  Future<void> _signal({required bool updated}) async {
    try {
      await _onSignal(signalFor(_state.status, updated: updated));
    } catch (e) {
      debugPrint('[Ads] recording consent failed: ${e.runtimeType}');
    }
  }

  /// The [UmpConsentSignal] for UMP's [status]; [updated] is false when this
  /// launch's update failed (a cached `notRequired` then proves nothing).
  @visibleForTesting
  static UmpConsentSignal signalFor(ConsentStatus status, {required bool updated}) {
    switch (status) {
      case ConsentStatus.required:
        return UmpConsentSignal.required;
      case ConsentStatus.obtained:
        return UmpConsentSignal.obtained;
      case ConsentStatus.notRequired:
        return updated ? UmpConsentSignal.notRequired : UmpConsentSignal.unknown;
      case ConsentStatus.unknown:
        return UmpConsentSignal.unknown;
    }
  }

  Future<void> _refresh({bool? gathered}) async {
    try {
      final status = await _gateway.consentStatus();
      final canRequest = await _gateway.canRequestAds();
      final privacy = await _gateway.privacyOptionsRequired();
      _set(AdsConsentState(
        gathered: gathered ?? _state.gathered,
        status: status,
        canRequestAds: canRequest,
        privacyOptionsRequired: privacy,
      ));
    } catch (e) {
      debugPrint('[Ads] reading consent failed: ${e.runtimeType}');
      _set(AdsConsentState(
        gathered: gathered ?? _state.gathered,
        status: _state.status,
        canRequestAds: false,
        privacyOptionsRequired: _state.privacyOptionsRequired,
      ));
    }
  }

  /// Whether an ad may be requested now (after this launch's consent step).
  Future<bool> canRequestAds() async {
    if (!_gateway.supported) return false;
    await gather();
    return _state.canRequestAds;
  }

  /// Opens UMP's privacy options form (Profile → Privacy). Throws a
  /// [StateError] when it couldn't be shown.
  Future<void> showPrivacyOptions() async {
    final error = await _gateway.showPrivacyOptionsForm();
    await _refresh();
    await _signal(updated: true);
    if (error != null) {
      throw StateError('Privacy options unavailable (${error.errorCode})');
    }
  }

  /// UMP debug settings for debug builds only (`.env`):
  /// UMP_DEBUG_GEOGRAPHY = eea | not_eea | us_state | other, and
  /// UMP_TEST_DEVICE_IDS = comma-separated ids from the UMP log line. They
  /// only work on test devices.
  static ConsentRequestParameters debugRequestParameters() =>
      requestParametersFor(dotenv.isInitialized ? dotenv.env : const {});

  @visibleForTesting
  static ConsentRequestParameters requestParametersFor(
    Map<String, String> source, {
    bool debug = kDebugMode,
  }) {
    if (!debug) return ConsentRequestParameters();
    final geography = switch (source['UMP_DEBUG_GEOGRAPHY']?.trim().toLowerCase()) {
      'eea' => DebugGeography.debugGeographyEea,
      'us_state' => DebugGeography.debugGeographyRegulatedUsState,
      'other' || 'not_eea' => DebugGeography.debugGeographyOther,
      _ => null,
    };
    final ids = (source['UMP_TEST_DEVICE_IDS'] ?? '')
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (geography == null && ids.isEmpty) return ConsentRequestParameters();
    return ConsentRequestParameters(
      consentDebugSettings: ConsentDebugSettings(
        debugGeography: geography,
        testIdentifiers: ids.isEmpty ? null : ids,
      ),
    );
  }

  void _set(AdsConsentState next) {
    if (_disposed) return;
    _state = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// A loaded rewarded ad (faked in tests).
abstract class RewardedAdHandle {
  Future<void> setServerSideOptions(ServerSideVerificationOptions options);

  /// Shows the ad; completes when it is closed, with whether the reward was
  /// earned. Throws when it couldn't be shown.
  Future<bool> show();

  void dispose();
}

typedef RewardedAdLoader = Future<RewardedAdHandle?> Function(String adUnitId);

enum RewardedAdResult { rewarded, dismissed, unavailable, notAllowed, failed }

/// Rewarded ads for an extra AI trip plan. The reward is granted by the
/// server through AdMob server-side verification (the `admob-ssv`
/// function, with the Supabase user id as SSV user id); the app never
/// grants anything itself and only refreshes my_quota_status() afterwards.
class RewardedAds {
  RewardedAds({
    required AdsConsent consent,
    required String? Function() adUnitId,
    RewardedAdLoader? loader,
    Future<void> Function()? initializeSdk,
  })  : _consent = consent,
        _adUnitId = adUnitId,
        _loader = loader ?? _loadPlatformAd,
        _initializeSdk = initializeSdk ?? _initializePlatformSdk;

  final AdsConsent _consent;
  final String? Function() _adUnitId;
  final RewardedAdLoader _loader;
  final Future<void> Function() _initializeSdk;
  Future<void>? _initialized;
  bool _showing = false;

  /// Whether this build has a rewarded ad unit (consent is checked when an
  /// ad is requested).
  bool get configured => _consent.supported && _adUnitId() != null;

  /// Loads and shows one rewarded ad. Nothing is loaded unless UMP allows
  /// ad requests.
  Future<RewardedAdResult> showForBonus({required String userId}) async {
    if (_showing) return RewardedAdResult.unavailable;
    final unit = _adUnitId();
    if (unit == null || !_consent.supported) return RewardedAdResult.unavailable;
    _showing = true;
    try {
      if (!await _consent.canRequestAds()) return RewardedAdResult.notAllowed;
      await (_initialized ??= _initializeSdk());
      final ad = await _loader(unit);
      if (ad == null) return RewardedAdResult.unavailable;
      try {
        await ad.setServerSideOptions(ServerSideVerificationOptions(
          userId: userId,
          customData: AdsConfig.bonusBucket,
        ));
        final earned = await ad.show();
        return earned ? RewardedAdResult.rewarded : RewardedAdResult.dismissed;
      } finally {
        ad.dispose();
      }
    } catch (e) {
      debugPrint('[Ads] rewarded ad failed: ${e.runtimeType}');
      return RewardedAdResult.failed;
    } finally {
      _showing = false;
    }
  }

  static Future<void> _initializePlatformSdk() async {
    await MobileAds.instance.initialize();
  }

  static const _loadTimeout = Duration(seconds: 20);

  static Future<RewardedAdHandle?> _loadPlatformAd(String adUnitId) {
    final loaded = Completer<RewardedAdHandle?>();
    var timedOut = false;
    RewardedAd.load(
      adUnitId: adUnitId,
      request: const AdRequest(),
      rewardedAdLoadCallback: RewardedAdLoadCallback(
        onAdLoaded: (ad) {
          if (timedOut || loaded.isCompleted) {
            ad.dispose();
            return;
          }
          loaded.complete(_PlatformRewardedAd(ad));
        },
        onAdFailedToLoad: (error) {
          debugPrint('[Ads] rewarded ad failed to load: ${error.code}');
          if (!loaded.isCompleted) loaded.complete(null);
        },
      ),
    );
    return loaded.future.timeout(_loadTimeout, onTimeout: () {
      timedOut = true;
      return null;
    });
  }
}

class _PlatformRewardedAd implements RewardedAdHandle {
  _PlatformRewardedAd(this._ad);

  final RewardedAd _ad;

  @override
  Future<void> setServerSideOptions(ServerSideVerificationOptions options) =>
      _ad.setServerSideOptions(options);

  @override
  Future<bool> show() {
    final closed = Completer<bool>();
    var earned = false;
    _ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (_) {
        if (!closed.isCompleted) closed.complete(earned);
      },
      onAdFailedToShowFullScreenContent: (_, error) {
        if (!closed.isCompleted) {
          closed.completeError(StateError('show failed (${error.code})'));
        }
      },
    );
    _ad.show(onUserEarnedReward: (_, _) => earned = true);
    return closed.future;
  }

  @override
  void dispose() => _ad.dispose();
}
