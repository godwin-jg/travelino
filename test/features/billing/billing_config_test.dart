import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:travelino/features/billing/billing_config.dart';
import 'package:travelino/features/billing/data/billing_service.dart';
import 'package:travelino/features/billing/presentation/screens/paywall_screen.dart';

import 'billing_fakes.dart';

void main() {
  test('the package name used for Play links is the Android applicationId', () {
    final gradle = File('android/app/build.gradle.kts').readAsStringSync();
    final match = RegExp(r'applicationId\s*=\s*"([^"]+)"').firstMatch(gradle);
    expect(match?.group(1), BillingConfig.androidPackageName);
  });

  test('manage-subscription links', () {
    expect(
      BillingConfig.manageSubscriptionsUri(productId: 'travelino_pro').toString(),
      'https://play.google.com/store/account/subscriptions'
      '?sku=travelino_pro&package=com.travelino.travelino',
    );
    expect(
      BillingConfig.manageSubscriptionsUri().toString(),
      'https://play.google.com/store/account/subscriptions',
    );
  });

  test('verify kinds', () {
    expect(BillingConfig.kindOf('travelino_pro'), 'subscription');
    expect(BillingConfig.kindOf('trip_pass'), 'one_time');
  });

  test('no real AdMob ids are committed: only Google sample ids', () {
    const sample = 'ca-app-pub-3940256099942544';
    for (final path in [
      'android/app/src/main/AndroidManifest.xml',
      'android/app/build.gradle.kts',
      'ios/Runner/Info.plist',
      'ios/Flutter/Debug.xcconfig',
      'ios/Flutter/Release.xcconfig',
      '.env.example',
      'lib/features/billing/billing_config.dart',
    ]) {
      final ids = RegExp(r'ca-app-pub-\d+').allMatches(File(path).readAsStringSync());
      for (final id in ids) {
        expect(id.group(0), sample, reason: path);
      }
    }
  });

  group('paywall price text', () {
    test('periods', () {
      expect(periodLabel('P1M'), 'month');
      expect(periodLabel('P1Y'), 'year');
      expect(periodLabel('P3M'), '3 months');
      expect(periodLabel('P1W'), 'week');
      expect(periodLabel(null), '');
      expect(periodLabel('bogus'), '');
    });

    test('yearly saving from Play micros, same currency only', () {
      final offers = BillingService.offersFrom(proSubscription());
      expect(
        yearlySavingPercent(
          monthly: offers[StoreOfferKind.monthly],
          yearly: offers[StoreOfferKind.yearly],
        ),
        49, // 29.99 vs 12 × 4.99 = 59.88
      );
      final mixed = BillingService.offersFrom(proSubscription(currency: 'USD'));
      expect(
        yearlySavingPercent(
          monthly: offers[StoreOfferKind.monthly],
          yearly: mixed[StoreOfferKind.yearly],
        ),
        isNull,
      );
      expect(yearlySavingPercent(), isNull);
    });
  });
}
