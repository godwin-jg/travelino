import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/billing/data/billing_repository.dart';
import 'package:travelino/features/billing/data/entitlements.dart';
import 'package:travelino/features/billing/presentation/providers/billing_providers.dart';

/// `my_entitlements()` / `my_quota_status()` answers per user.
class FakeRpc {
  final entitlements = <String, Object?>{};
  final quota = <String, Object?>{};
  String? user;
  int entitlementCalls = 0;
  int quotaCalls = 0;
  Object? failWith;

  Future<Object?> call(String function) async {
    if (failWith != null) throw failWith!;
    switch (function) {
      case 'my_entitlements':
        entitlementCalls++;
        return entitlements[user];
      case 'my_quota_status':
        quotaCalls++;
        return quota[user];
    }
    throw ArgumentError(function);
  }
}

void main() {
  group('Entitlements.fromJson', () {
    test('reads a returns-table row (list) and a plain object', () {
      final row = {
        'is_pro': true,
        'source': 'subscription',
        'expires_at': '2026-12-17T08:00:00+00:00',
        'auto_renewing': true,
        'product_id': 'travelino_pro',
        'base_plan_id': 'yearly',
      };
      for (final json in [
        [row],
        row,
        {'entitlements': row},
      ]) {
        final e = Entitlements.fromJson(json);
        expect(e.isPro, isTrue);
        expect(e.isSubscription, isTrue);
        expect(e.autoRenewing, isTrue);
        expect(e.productId, 'travelino_pro');
        expect(e.basePlanId, 'yearly');
        expect(e.expiresAt, DateTime.utc(2026, 12, 17, 8).toLocal());
      }
    });

    test('tolerates odd values and empty answers', () {
      expect(Entitlements.fromJson(null), Entitlements.free);
      expect(Entitlements.fromJson(const []), Entitlements.free);
      expect(Entitlements.fromJson('nonsense'), Entitlements.free);
      expect(Entitlements.fromJson({'is_pro': 't'}).isPro, isTrue);
      expect(Entitlements.fromJson({'is_pro': 1}).isPro, isTrue);
      expect(Entitlements.fromJson({'is_pro': 'false'}).isPro, isFalse);
      expect(Entitlements.fromJson({'is_pro': true, 'expires_at': 'soon'}).expiresAt,
          isNull);
    });
  });

  group('QuotaStatus.fromJson', () {
    test('rows with free/pro limits, bonus and its cap', () {
      final status = QuotaStatus.fromJson([
        {
          'bucket': 'ai_plans',
          'used': 4,
          'limit': 5,
          'bonus': 1,
          'bonus_cap': 3,
          'free_limit': 5,
          'pro_limit': 30,
          'resets_at': '2026-11-18T00:00:00Z',
        },
        {'bucket': 'places_nearby', 'used': '12', 'limit': 150.0, 'free_limit': 150},
        {'used': 1}, // no bucket: skipped
      ]);
      final plans = status['ai_plans']!;
      expect(plans.effectiveLimit, 6);
      expect(plans.remaining, 2);
      expect(plans.bonusAvailable, isTrue);
      expect(plans.proRaisesLimit, isTrue);
      expect(plans.resetsAt, DateTime.utc(2026, 11, 18).toLocal());

      final places = status['places_nearby']!;
      expect(places.used, 12);
      expect(places.limit, 150);
      // pro_limit null = same as free.
      expect(places.proDaily, 150);
      expect(places.proRaisesLimit, isFalse);
      // Only ai_plans takes ad bonuses by default.
      expect(places.bonusCap, 0);
      expect(status.buckets, hasLength(2));
    });

    test('accepts alternate column names and an object keyed by bucket', () {
      final status = QuotaStatus.fromJson({
        'ai_plans': {
          'user_used': 3,
          'user_limit': 30,
          'per_user_daily': 5,
          'per_user_daily_pro': 30,
          'bonus_units': 3,
        },
      });
      final plans = status['ai_plans']!;
      expect(plans.used, 3);
      expect(plans.limit, 30);
      expect(plans.freeDaily, 5);
      expect(plans.proDaily, 30);
      // Default cap of 3 a day: used up.
      expect(plans.bonusAvailable, isFalse);
      expect(QuotaStatus.fromJson({'buckets': [{'bucket': 'geocode', 'limit': 60}]})['geocode']?.limit, 60);
      expect(QuotaStatus.fromJson(null).isEmpty, isTrue);
    });

    test('a server total wins over limit + bonus', () {
      final q = BucketQuota.fromJson({
        'bucket': 'ai_plans',
        'used': 1,
        'limit': 5,
        'bonus': 2,
        'effective_limit': 6,
      });
      expect(q.effectiveLimit, 6);
    });
  });

  group('providers', () {
    late FakeRpc rpc;
    late ProviderContainer container;
    late StateController<String?> user;

    setUp(() {
      rpc = FakeRpc()
        ..user = 'u1'
        ..entitlements['u1'] = [
          {'is_pro': false},
        ]
        ..entitlements['u2'] = [
          {'is_pro': true, 'source': 'trip_pass'},
        ]
        ..quota['u1'] = [
          {'bucket': 'ai_plans', 'used': 2, 'limit': 5, 'free_limit': 5, 'pro_limit': 30},
        ];
      final userId = StateProvider<String?>((ref) => 'u1');
      container = ProviderContainer(overrides: [
        billingUserIdProvider.overrideWith((ref) => ref.watch(userId)),
        billingRepositoryProvider.overrideWithValue(BillingRepository(rpc.call)),
      ]);
      user = container.read(userId.notifier);
      addTearDown(container.dispose);
    });

    test('reads my_entitlements() and my_quota_status() for the signed-in user',
        () async {
      expect((await container.read(entitlementsProvider.future)).isPro, isFalse);
      final quota = await container.read(quotaStatusProvider.future);
      expect(quota['ai_plans']!.remaining, 3);
    });

    test('follows sign-in and sign-out', () async {
      container.listen(entitlementsProvider, (_, _) {});
      await container.read(entitlementsProvider.future);

      rpc.user = 'u2';
      user.state = 'u2';
      final pro = await container.read(entitlementsProvider.future);
      expect(pro.isPro, isTrue);
      expect(pro.isTripPass, isTrue);

      user.state = null;
      expect(await container.read(entitlementsProvider.future), Entitlements.free);
      expect(await container.read(quotaStatusProvider.future), QuotaStatus.empty);
    });

    test('refresh re-reads; a failed refresh keeps the last value', () async {
      container.listen(entitlementsProvider, (_, _) {});
      await container.read(entitlementsProvider.future);
      final calls = rpc.entitlementCalls;

      rpc.entitlements['u1'] = [
        {'is_pro': true, 'source': 'subscription'},
      ];
      await container.read(entitlementsProvider.notifier).refresh();
      expect(rpc.entitlementCalls, calls + 1);
      expect(container.read(entitlementsProvider).valueOrNull?.isPro, isTrue);

      rpc.failWith = Exception('offline');
      await container.read(entitlementsProvider.notifier).refresh();
      expect(container.read(entitlementsProvider).valueOrNull?.isPro, isTrue);
    });

    test("the server's purchase answer replaces the state; never when signed out",
        () async {
      container.listen(entitlementsProvider, (_, _) {});
      await container.read(entitlementsProvider.future);
      const pro = Entitlements(isPro: true, source: 'subscription');
      container.read(entitlementsProvider.notifier).setFromServer(pro);
      expect(container.read(entitlementsProvider).valueOrNull, pro);

      user.state = null;
      await container.read(entitlementsProvider.future);
      container.read(entitlementsProvider.notifier).setFromServer(pro);
      expect(container.read(entitlementsProvider).valueOrNull, Entitlements.free);
    });

    test('quota refresh returns the fresh status', () async {
      container.listen(quotaStatusProvider, (_, _) {});
      await container.read(quotaStatusProvider.future);
      rpc.quota['u1'] = [
        {'bucket': 'ai_plans', 'used': 5, 'limit': 5, 'bonus': 1},
      ];
      final fresh = await container.read(quotaStatusProvider.notifier).refresh();
      expect(fresh?['ai_plans']?.remaining, 1);
    });
  });
}
