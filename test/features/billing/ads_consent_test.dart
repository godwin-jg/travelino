import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:travelino/core/services/analytics.dart';
import 'package:travelino/features/billing/billing_config.dart';
import 'package:travelino/features/billing/data/ads_service.dart';

import 'billing_fakes.dart';

void main() {
  late List<UmpConsentSignal> signals;

  AdsConsent consentWith(FakeConsentGateway gateway) => AdsConsent(
        gateway: gateway,
        parameters: ConsentRequestParameters.new,
        onSignal: (signal) async => signals.add(signal),
      );

  setUp(() => signals = []);

  group('UMP consent step', () {
    test('requests info once per launch, then shows the form if required', () async {
      final gateway = FakeConsentGateway(status: ConsentStatus.required)
        ..statusAfterForm = ConsentStatus.obtained
        ..privacyRequired = true;
      final consent = consentWith(gateway);

      await consent.updateConsentInfo(); // main() starts it early
      await consent.gather();
      await consent.gather();

      expect(gateway.updates, 1);
      expect(gateway.formsShown, 1);
      expect(consent.state.gathered, isTrue);
      expect(consent.state.status, ConsentStatus.obtained);
      expect(consent.state.privacyOptionsRequired, isTrue);
      // Analytics hears "consent required" before the form, "obtained" after.
      expect(signals, [UmpConsentSignal.required, UmpConsentSignal.obtained]);
    });

    test('no form when the update fails; a cached "not required" proves nothing',
        () async {
      final gateway = FakeConsentGateway(
        status: ConsentStatus.notRequired,
        updateError: FormError(errorCode: 2, message: 'offline'),
      );
      final consent = consentWith(gateway);
      await consent.gather();
      expect(gateway.formsShown, 0);
      expect(signals.toSet(), {UmpConsentSignal.unknown});
    });

    test('privacy options form refreshes the state', () async {
      final gateway = FakeConsentGateway(privacyRequired: true);
      final consent = consentWith(gateway);
      await consent.gather();
      gateway.canRequest = false;
      await consent.showPrivacyOptions();
      expect(gateway.privacyFormsShown, 1);
      expect(consent.state.canRequestAds, isFalse);
    });

    test('debug-only UMP test settings', () {
      final eea = AdsConsent.requestParametersFor(
        {'UMP_DEBUG_GEOGRAPHY': 'EEA', 'UMP_TEST_DEVICE_IDS': ' a1, b2 ,'},
        debug: true,
      );
      expect(eea.consentDebugSettings?.debugGeography,
          DebugGeography.debugGeographyEea);
      expect(eea.consentDebugSettings?.testIdentifiers, ['a1', 'b2']);
      expect(
        AdsConsent.requestParametersFor({'UMP_DEBUG_GEOGRAPHY': 'us_state'}, debug: true)
            .consentDebugSettings
            ?.debugGeography,
        DebugGeography.debugGeographyRegulatedUsState,
      );
      // Never in release builds.
      expect(
        AdsConsent.requestParametersFor({'UMP_DEBUG_GEOGRAPHY': 'eea'}, debug: false)
            .consentDebugSettings,
        isNull,
      );
      expect(AdsConsent.requestParametersFor(const {}, debug: true).consentDebugSettings,
          isNull);
    });

    test('UMP status → analytics signal', () {
      expect(AdsConsent.signalFor(ConsentStatus.required, updated: false),
          UmpConsentSignal.required);
      expect(AdsConsent.signalFor(ConsentStatus.obtained, updated: true),
          UmpConsentSignal.obtained);
      expect(AdsConsent.signalFor(ConsentStatus.notRequired, updated: true),
          UmpConsentSignal.notRequired);
      expect(AdsConsent.signalFor(ConsentStatus.notRequired, updated: false),
          UmpConsentSignal.unknown);
      expect(AdsConsent.signalFor(ConsentStatus.unknown, updated: true),
          UmpConsentSignal.unknown);
    });
  });

  group('rewarded ads are gated by consent', () {
    late int loads;
    late FakeRewardedAd ad;
    late int sdkInits;

    RewardedAds adsWith(AdsConsent consent, {String? unit = 'unit-1'}) => RewardedAds(
          consent: consent,
          adUnitId: () => unit,
          loader: (adUnitId) async {
            loads++;
            return ad;
          },
          initializeSdk: () async => sdkInits++,
        );

    setUp(() {
      loads = 0;
      sdkInits = 0;
      ad = FakeRewardedAd();
    });

    test('UMP says no: nothing is loaded (and the SDK not started)', () async {
      final consent = consentWith(FakeConsentGateway(canRequest: false));
      final result = await adsWith(consent).showForBonus(userId: 'user-1');
      expect(result, RewardedAdResult.notAllowed);
      expect(loads, 0);
      expect(sdkInits, 0);
    });

    test('allowed: consent is gathered first, then the ad carries the SSV user id',
        () async {
      final gateway = FakeConsentGateway(canRequest: true);
      final consent = consentWith(gateway);
      final ads = adsWith(consent);
      expect(ads.configured, isTrue);

      final result = await ads.showForBonus(userId: 'user-1');
      expect(gateway.updates, 1);
      expect(result, RewardedAdResult.rewarded);
      expect(loads, 1);
      expect(sdkInits, 1);
      expect(ad.options?.userId, 'user-1');
      expect(ad.options?.customData, AdsConfig.bonusBucket);
      expect(ad.disposed, isTrue);

      ad = FakeRewardedAd(earns: false);
      expect(await ads.showForBonus(userId: 'user-1'), RewardedAdResult.dismissed);
      expect(sdkInits, 1); // once per launch
    });

    test('no ad unit or no UMP (not Android/iOS): unavailable, nothing loaded',
        () async {
      final consent = consentWith(FakeConsentGateway());
      final noUnit = adsWith(consent, unit: null);
      expect(noUnit.configured, isFalse);
      expect(await noUnit.showForBonus(userId: 'u'), RewardedAdResult.unavailable);

      final desktop = adsWith(consentWith(FakeConsentGateway(supported: false)));
      expect(desktop.configured, isFalse);
      expect(await desktop.showForBonus(userId: 'u'), RewardedAdResult.unavailable);
      expect(loads, 0);
    });

    test('no fill: unavailable', () async {
      final consent = consentWith(FakeConsentGateway());
      final ads = RewardedAds(
        consent: consent,
        adUnitId: () => 'unit-1',
        loader: (_) async => null,
        initializeSdk: () async {},
      );
      expect(await ads.showForBonus(userId: 'u'), RewardedAdResult.unavailable);
    });
  });

  group('AdsConfig.rewardedAdUnitId', () {
    test("debug builds default to Google's demo units", () {
      expect(
        AdsConfig.rewardedAdUnitId(env: const {}, platform: TargetPlatform.android, release: false),
        AdsConfig.testRewardedAndroid,
      );
      expect(
        AdsConfig.rewardedAdUnitId(env: const {}, platform: TargetPlatform.iOS, release: false),
        AdsConfig.testRewardedIos,
      );
      expect(
        AdsConfig.rewardedAdUnitId(
          env: const {'ADMOB_REWARDED_AD_UNIT_ID_ANDROID': 'ca-app-pub-1111/2222'},
          platform: TargetPlatform.android,
          release: false,
        ),
        'ca-app-pub-1111/2222',
      );
    });

    test('release builds need a real id and never use the demo ones', () {
      expect(
        AdsConfig.rewardedAdUnitId(env: const {}, platform: TargetPlatform.android, release: true),
        isNull,
      );
      expect(
        AdsConfig.rewardedAdUnitId(
          env: const {'ADMOB_REWARDED_AD_UNIT_ID_ANDROID': AdsConfig.testRewardedAndroid},
          platform: TargetPlatform.android,
          release: true,
        ),
        isNull,
      );
      expect(
        AdsConfig.rewardedAdUnitId(
          env: const {'ADMOB_REWARDED_AD_UNIT_ID_IOS': ' ca-app-pub-1111/3333 '},
          platform: TargetPlatform.iOS,
          release: true,
        ),
        'ca-app-pub-1111/3333',
      );
      expect(
        AdsConfig.rewardedAdUnitId(env: const {}, platform: TargetPlatform.macOS, release: false),
        isNull,
      );
    });
  });
}
