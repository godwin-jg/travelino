import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/features/billing/data/ads_service.dart';
import 'package:travelino/features/billing/data/billing_repository.dart';
import 'package:travelino/features/billing/data/billing_service.dart';
import 'package:travelino/features/billing/data/entitlements.dart';
import 'package:travelino/features/billing/presentation/providers/billing_providers.dart';
import 'package:travelino/features/billing/presentation/widgets/monetization_scope.dart';
import 'package:travelino/features/billing/presentation/widgets/quota_sheet.dart';

import '../../support/api_proxy_fakes.dart';
import 'billing_fakes.dart';

ApiQuotaExceededException refusal({
  String bucket = 'ai_plans',
  String scope = 'user',
  String? tier,
}) =>
    ApiQuotaExceededException(
      bucket: bucket,
      scope: scope,
      resetsAt: DateTime.utc(2026, 11, 18).toLocal(),
      message: "You've used today's AI trip plans.",
      tier: tier,
    );

BucketQuota plans({int bonus = 0, int bonusCap = 3}) => BucketQuota(
      bucket: 'ai_plans',
      used: 5,
      limit: 5,
      bonus: bonus,
      bonusCap: bonusCap,
      freeLimit: 5,
      proLimit: 30,
    );

void main() {
  group('QuotaPromptController', () {
    late List<QuotaPrompt> shown;
    late Completer<void> sheetClosed;
    bool? pro;
    BucketQuota? quota;
    var adsAvailable = true;
    late DateTime now;

    QuotaPromptController controller({bool canUpgrade = true}) =>
        QuotaPromptController(
          isPro: () async => pro,
          quotaFor: (_) async => quota,
          adsAvailable: () => adsAvailable,
          canUpgrade: () => canUpgrade,
          present: (prompt) {
            shown.add(prompt);
            return sheetClosed.future;
          },
          now: () => now,
        );

    setUp(() {
      shown = [];
      sheetClosed = Completer<void>();
      pro = false;
      quota = plans();
      adsAvailable = true;
      now = DateTime(2026, 11, 17, 12);
    });

    test('never stacks: refusals while a sheet is open are dropped', () async {
      final c = controller();
      final first = c.handle(refusal());
      // A burst of parallel requests failing, other buckets too.
      unawaited(c.handle(refusal()));
      unawaited(c.handle(refusal(bucket: 'places_nearby')));
      await pumpEventQueue();
      expect(shown, hasLength(1));
      expect(c.isShowing, isTrue);

      sheetClosed.complete();
      await first;
      expect(c.isShowing, isFalse);

      // The same refusal right after the sheet closed (in-flight requests).
      sheetClosed = Completer<void>()..complete();
      await c.handle(refusal());
      expect(shown, hasLength(1));

      // Later, a new attempt shows it again.
      now = now.add(const Duration(minutes: 1));
      await c.handle(refusal());
      expect(shown, hasLength(2));
    });

    test('free user: upgrade copy with limits and the ad offer', () async {
      sheetClosed.complete();
      await controller().handle(refusal());
      final prompt = shown.single;
      expect(prompt.variant, QuotaPromptVariant.upgrade);
      expect(prompt.title, "You've used today's free AI trip plans");
      expect(prompt.message, contains('5 AI trip plans a day'));
      expect(prompt.message, contains('gives you 30'));
      expect(prompt.footnote, contains('midnight UTC'));
      expect(prompt.offerAd, isTrue);
    });

    test('no ad offer once today\'s ad bonus is used up, or without ads', () async {
      sheetClosed.complete();
      quota = plans(bonus: 3);
      expect((await controller().promptFor(refusal())).offerAd, isFalse);
      quota = plans();
      adsAvailable = false;
      expect((await controller().promptFor(refusal())).offerAd, isFalse);
      // Only AI trip plans take ad bonuses.
      adsAvailable = true;
      quota = plans().withBucket('places_nearby');
      final other = await controller().promptFor(refusal(bucket: 'places_nearby'));
      expect(other.offerAd, isFalse);
      expect(other.title, "You've reached today's free limit");
    });

    test('no Play billing on this device: plain copy, still the ad offer', () async {
      final prompt = await controller(canUpgrade: false).promptFor(refusal());
      expect(prompt.variant, QuotaPromptVariant.plain);
      expect(prompt.offerAd, isTrue);
      expect(prompt.message, isNot(contains('Pro')));
    });

    test('Pro user: plain copy, no upgrade', () async {
      pro = true;
      final prompt = await controller().promptFor(refusal());
      expect(prompt.variant, QuotaPromptVariant.plain);
      expect(prompt.message, contains('on Travelino Pro'));
      expect(prompt.footnote, contains('resets at midnight UTC'));
      expect(prompt.offerAd, isFalse);
    });

    test('the tier in the 429 wins over the entitlement lookup', () async {
      pro = false;
      expect((await controller().promptFor(refusal(tier: 'pro'))).variant,
          QuotaPromptVariant.plain);
      pro = true;
      expect((await controller().promptFor(refusal(tier: 'free'))).variant,
          QuotaPromptVariant.upgrade);
    });

    test('global scope: plain "busy" message for everyone', () async {
      final prompt = await controller().promptFor(refusal(scope: 'global'));
      expect(prompt.variant, QuotaPromptVariant.plain);
      expect(prompt.title, 'Travelino is busy right now');
      expect(prompt.footnote, contains('midnight UTC'));
    });

    test('unknown tier: plain (Pro is never pitched to a Pro user)', () async {
      pro = null;
      expect((await controller().promptFor(refusal())).variant,
          QuotaPromptVariant.plain);
    });

    test('no upgrade pitch where Pro has the same limit', () async {
      quota = const BucketQuota(
        bucket: 'geocode',
        used: 60,
        limit: 60,
        freeLimit: 60,
        proLimit: 60,
      );
      expect((await controller().promptFor(refusal(bucket: 'geocode'))).variant,
          QuotaPromptVariant.plain);
    });

    test('background image buckets never open a sheet', () async {
      sheetClosed.complete();
      final c = controller();
      await c.handle(refusal(bucket: 'place_photo'));
      await c.handle(refusal(bucket: 'unsplash'));
      expect(shown, isEmpty);
    });
  });

  group('quota events from the transport', () {
    late List<ApiQuotaExceededException> events;
    late StreamSubscription<ApiQuotaExceededException> sub;

    setUp(() {
      useProxyMode();
      events = [];
      sub = ApiProxy.quotaExceeded.listen(events.add);
    });

    tearDown(() async {
      await sub.cancel();
      resetApiProxyOverrides();
    });

    test('a proxy 429 through Dio is reported once and still thrown', () async {
      final adapter = FakeDioAdapter((_) => jsonBody(quotaBody(), 429));
      final dio = ApiProxyInterceptor.install(fakeDio(adapter), ApiProxyInterceptor.maps);
      await expectLater(
        dio.get<Map<String, dynamic>>(ApiProxy.url('maps/place/nearbysearch/json')),
        throwsA(isA<DioException>()),
      );
      await pumpEventQueue();
      expect(events.single.bucket, 'places_nearby');
      expect(events.single.scope, 'user');
    });

    test('a 429 from anyone but the proxy is not', () async {
      useDirectMode();
      final adapter = FakeDioAdapter((_) => jsonBody(quotaBody(), 429));
      final dio = ApiProxyInterceptor.install(fakeDio(adapter), ApiProxyInterceptor.maps);
      await expectLater(
        dio.get<Map<String, dynamic>>(
          'https://maps.googleapis.com/maps/api/place/nearbysearch/json',
        ),
        throwsA(isA<DioException>()),
      );
      await pumpEventQueue();
      expect(events, isEmpty);
    });

    test('a Gemini quota refusal through the proxy client is reported', () async {
      final client = ProxyGenerativeHttpClient(
        inner: MockClient((_) async => http.Response(
              jsonEncode(quotaBody(
                bucket: 'ai_plans',
                message: "You've used today's AI trip plans.",
              )),
              429,
              headers: {'content-type': 'application/json'},
            )),
      );
      await expectLater(
        client.post(
          Uri.parse(
            'https://generativelanguage.googleapis.com/v1beta/models/plan:generateContent',
          ),
          body: '{}',
        ),
        throwsA(isA<ApiQuotaExceededException>()),
      );
      await pumpEventQueue();
      expect(events.single.bucket, 'ai_plans');
    });

    test('the optional tier is parsed', () {
      final body = quotaBody();
      (body['error'] as Map)['tier'] = 'Pro';
      final e = ApiProxy.errorFromBody(429, body, fromProxy: true)
          as ApiQuotaExceededException;
      expect(e.tier, 'pro');
      expect(
        (ApiProxy.errorFromBody(429, quotaBody(), fromProxy: true)
                as ApiQuotaExceededException)
            .tier,
        isNull,
      );
    });
  });

  group('MonetizationScope', () {
    late StreamController<ApiQuotaExceededException> quotaEvents;
    late List<String> paywallOpened;
    late Map<String, Object?> rpcAnswers;
    late FakeRewardedAd ad;
    late int quotaReads;

    Future<void> pumpScope(WidgetTester tester) async {
      final navigatorKey = GlobalKey<NavigatorState>();
      final consent = AdsConsent(
        gateway: FakeConsentGateway(),
        onSignal: (_) async {},
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          billingUserIdProvider.overrideWith((ref) => 'user-1'),
          billingRepositoryProvider.overrideWithValue(BillingRepository((fn) async {
            if (fn == 'my_quota_status') quotaReads++;
            final answer = rpcAnswers[fn];
            return answer is Function ? answer() : answer;
          })),
          billingServiceProvider.overrideWith((ref) => BillingService(
                store: FakeStorePlatform(),
                api: FakeBillingApi(),
                currentUserId: () => 'user-1',
              )),
          adsConsentProvider.overrideWith((ref) => consent),
          rewardedAdsProvider.overrideWithValue(RewardedAds(
            consent: consent,
            adUnitId: () => 'test-unit',
            loader: (_) async => ad,
            initializeSdk: () async {},
          )),
        ],
        child: MaterialApp(
          navigatorKey: navigatorKey,
          builder: (context, child) => MonetizationScope(
            navigatorKey: navigatorKey,
            openPaywall: paywallOpened.add,
            quotaEvents: quotaEvents.stream,
            child: child!,
          ),
          home: const Scaffold(body: Text('home')),
        ),
      ));
      await tester.pump();
    }

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      quotaEvents = StreamController.broadcast();
      paywallOpened = [];
      ad = FakeRewardedAd();
      quotaReads = 0;
      rpcAnswers = {
        'my_entitlements': [
          {'is_pro': false},
        ],
        'my_quota_status': [
          {
            'bucket': 'ai_plans',
            'used': 5,
            'limit': 5,
            'bonus': 0,
            'bonus_cap': 3,
            'free_limit': 5,
            'pro_limit': 30,
          },
        ],
      };
    });

    tearDown(() => quotaEvents.close());

    testWidgets('one upgrade sheet for a burst of refusals; Pro screen from it',
        (tester) async {
      await pumpScope(tester);
      quotaEvents
        ..add(refusal())
        ..add(refusal())
        ..add(refusal(bucket: 'places_nearby'));
      await tester.pumpAndSettle();

      expect(find.byType(QuotaSheet), findsOneWidget);
      expect(find.text("You've used today's free AI trip plans"), findsOneWidget);
      expect(find.text('Watch an ad for 1 more plan'), findsOneWidget);

      // More refusals while it's open: still one sheet.
      quotaEvents.add(refusal());
      await tester.pumpAndSettle();
      expect(find.byType(QuotaSheet), findsOneWidget);

      await tester.tap(find.text('See Travelino Pro'));
      await tester.pumpAndSettle();
      expect(find.byType(QuotaSheet), findsNothing);
      expect(paywallOpened, ['quota_sheet']);
    });

    testWidgets('Pro user: the plain limit message', (tester) async {
      rpcAnswers['my_entitlements'] = [
        {'is_pro': true, 'source': 'subscription'},
      ];
      await pumpScope(tester);
      quotaEvents.add(refusal());
      await tester.pumpAndSettle();

      expect(find.text("You've reached today's limit"), findsOneWidget);
      expect(find.textContaining('on Travelino Pro'), findsOneWidget);
      expect(find.text('See Travelino Pro'), findsNothing);
      expect(find.text('Watch an ad for 1 more plan'), findsNothing);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.byType(QuotaSheet), findsNothing);
    });

    testWidgets('global limit: "busy" for free users too', (tester) async {
      await pumpScope(tester);
      quotaEvents.add(refusal(scope: 'global'));
      await tester.pumpAndSettle();
      expect(find.text('Travelino is busy right now'), findsOneWidget);
      expect(find.text('See Travelino Pro'), findsNothing);
    });

    testWidgets('watching an ad sets the SSV user id and re-reads the quota',
        (tester) async {
      var bonus = 0;
      rpcAnswers['my_quota_status'] = () => [
            {
              'bucket': 'ai_plans',
              'used': 5,
              'limit': 5,
              'bonus': bonus,
              'bonus_cap': 3,
              'free_limit': 5,
              'pro_limit': 30,
            },
          ];
      await pumpScope(tester);
      quotaEvents.add(refusal());
      await tester.pumpAndSettle();
      final readsBefore = quotaReads;

      // AdMob's SSV callback reaches the server while the ad plays.
      bonus = 1;
      await tester.tap(find.text('Watch an ad for 1 more plan'));
      // Frames every 100 ms, like a device (toasts replace each other).
      Future<void> run(Duration total) async {
        for (var t = Duration.zero; t < total; t += const Duration(milliseconds: 100)) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await run(const Duration(milliseconds: 2500));

      expect(ad.shown, isTrue);
      expect(ad.disposed, isTrue);
      expect(ad.options?.userId, 'user-1');
      expect(ad.options?.customData, 'ai_plans');
      expect(quotaReads, greaterThan(readsBefore));
      expect(find.text("You've got 1 more AI trip plan today. Try again now."),
          findsOneWidget);
      // Let the toast finish.
      await run(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  });
}

extension on BucketQuota {
  BucketQuota withBucket(String bucket) => BucketQuota(
        bucket: bucket,
        used: used,
        limit: limit,
        bonus: bonus,
        bonusCap: 0,
        freeLimit: freeLimit,
        proLimit: proLimit,
      );
}
