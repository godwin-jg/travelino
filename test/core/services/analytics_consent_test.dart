import 'package:flutter_test/flutter_test.dart';
import 'package:posthog_flutter/posthog_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/services/analytics.dart';

class FakeBackend implements AnalyticsBackend {
  final calls = <String>[];

  @override
  Future<void> setup(PostHogConfig config) async =>
      calls.add('setup(optOut: ${config.optOut})');

  @override
  Future<void> enable() async => calls.add('enable');

  @override
  Future<void> disable() async => calls.add('disable');

  @override
  Future<void> identify(String userId) async => calls.add('identify $userId');

  @override
  Future<void> reset() async => calls.add('reset');

  @override
  Future<void> capture(String event, Map<String, Object> properties) async =>
      calls.add('capture $event');
}

void main() {
  late FakeBackend backend;

  Future<void> start() => Analytics.start(
        config: () => PostHogConfig('phc_test'),
        currentUserId: () => 'user-1',
      );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    backend = FakeBackend();
    Analytics.debugReset();
    Analytics.debugBackend = backend;
  });

  tearDown(() {
    Analytics.debugBackend = null;
    Analytics.debugReset();
  });

  group('the rule', () {
    test('an explicit choice wins; otherwise only where no consent is needed', () {
      for (final region in AnalyticsConsentRegion.values) {
        expect(Analytics.collects(choice: true, region: region), isTrue);
        expect(Analytics.collects(choice: false, region: region), isFalse);
      }
      expect(
        Analytics.collects(choice: null, region: AnalyticsConsentRegion.notRequired),
        isTrue,
      );
      expect(
        Analytics.collects(choice: null, region: AnalyticsConsentRegion.required),
        isFalse,
      );
      expect(
        Analytics.collects(choice: null, region: AnalyticsConsentRegion.unknown),
        isFalse,
      );
    });

    test('a consent region stays one (a trip abroad does not flip it)', () {
      const required = AnalyticsConsentRegion.required;
      const notRequired = AnalyticsConsentRegion.notRequired;
      const unknown = AnalyticsConsentRegion.unknown;
      expect(Analytics.regionAfter(unknown, UmpConsentSignal.required), required);
      expect(Analytics.regionAfter(unknown, UmpConsentSignal.notRequired), notRequired);
      expect(Analytics.regionAfter(unknown, UmpConsentSignal.obtained), required);
      expect(Analytics.regionAfter(unknown, UmpConsentSignal.unknown), unknown);
      expect(Analytics.regionAfter(required, UmpConsentSignal.notRequired), required);
      expect(Analytics.regionAfter(notRequired, UmpConsentSignal.required), required);
      // A US user opening the privacy options form.
      expect(Analytics.regionAfter(notRequired, UmpConsentSignal.obtained), notRequired);
    });
  });

  group('PostHog lifecycle', () {
    test('nothing is set up or sent until UMP has answered', () async {
      await start();
      await Analytics.tripCreated(tripId: 't1');
      expect(backend.calls, isEmpty);
      expect(await Analytics.isCollectionAllowed(), isFalse);
      expect(await Analytics.needsConsentPrompt(), isFalse);
    });

    test('no consent needed: starts on by default, identified, with the opt-out',
        () async {
      await start();
      await Analytics.recordUmpSignal(UmpConsentSignal.notRequired);
      expect(backend.calls, ['setup(optOut: false)', 'identify user-1']);
      expect(await Analytics.needsConsentPrompt(), isFalse);

      await Analytics.tripCreated(tripId: 't1');
      expect(backend.calls.last, 'capture trip_created');

      await Analytics.setConsent(false);
      expect(backend.calls.last, 'disable');
      await Analytics.planGenerated(tripId: 't1');
      expect(backend.calls.last, 'disable');

      await Analytics.setConsent(true);
      expect(backend.calls.last, 'enable');
    });

    test('GDPR region: off until the user opts in, asked once', () async {
      await start();
      await Analytics.recordUmpSignal(UmpConsentSignal.required);
      expect(backend.calls, isEmpty);
      expect(await Analytics.needsConsentPrompt(), isTrue);

      await Analytics.setConsent(true);
      expect(backend.calls, ['setup(optOut: false)', 'identify user-1']);
      expect(await Analytics.needsConsentPrompt(), isFalse);

      // Even a later "not required" (travelling) keeps the choice in charge.
      await Analytics.setConsent(false);
      await Analytics.recordUmpSignal(UmpConsentSignal.notRequired);
      expect(await Analytics.isCollectionAllowed(), isFalse);
      expect(await Analytics.consentRegion(), AnalyticsConsentRegion.required);
    });

    test('declining in a GDPR region: never set up', () async {
      await start();
      await Analytics.recordUmpSignal(UmpConsentSignal.required);
      await Analytics.setConsent(false);
      await Analytics.affiliateLinkOpened(partner: 'booking', kind: 'stay');
      expect(backend.calls, isEmpty);
      expect(await Analytics.needsConsentPrompt(), isFalse);
    });

    test('the opt-out of earlier versions is honoured', () async {
      SharedPreferences.setMockInitialValues({'analytics_opt_out': true});
      await start();
      await Analytics.recordUmpSignal(UmpConsentSignal.notRequired);
      expect(backend.calls, isEmpty);
      expect(await Analytics.isOptedOut(), isTrue);
    });

    test('a known region at launch starts it right away', () async {
      SharedPreferences.setMockInitialValues({
        'analytics_consent_region': 'not_required',
      });
      await start();
      expect(backend.calls.first, 'setup(optOut: false)');
    });
  });
}
