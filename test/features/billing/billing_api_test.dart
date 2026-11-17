import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:travelino/core/services/api_proxy.dart';
import 'package:travelino/features/billing/data/billing_repository.dart';

import '../../support/api_proxy_fakes.dart';

void main() {
  setUp(useProxyMode);
  tearDown(resetApiProxyOverrides);

  late List<http.Request> requests;

  BillingApi api(http.Response Function(http.Request request) respond) {
    requests = [];
    return BillingApi(
      client: MockClient((request) async {
        requests.add(request);
        return respond(request);
      }),
    );
  }

  http.Response json(Object body, int status) => http.Response(
        jsonEncode(body),
        status,
        headers: {'content-type': 'application/json'},
      );

  test('POST billing/verify with the user session and the purchase', () async {
    final entitlements = await api((_) => json({
          'is_pro': true,
          'source': 'subscription',
          'expires_at': '2026-12-17T08:00:00.000Z',
          'auto_renewing': true,
          'product_id': 'travelino_pro',
          'base_plan_id': 'monthly',
          'subscription_state': 'active',
          'purchase': {'product_id': 'travelino_pro', 'state': 'active'},
        }, 200)).verify(
      productId: 'travelino_pro',
      purchaseToken: 'tok.123',
      kind: 'subscription',
    );

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.toString(), '$testSupabaseUrl/functions/v1/billing/verify');
    expect(request.headers['Authorization'], 'Bearer $testAccessToken');
    expect(request.headers['apikey'], testAnonKey);
    expect(request.headers['Content-Type'], startsWith('application/json'));
    expect(jsonDecode(request.body), {
      'product_id': 'travelino_pro',
      'purchase_token': 'tok.123',
      'kind': 'subscription',
    });

    expect(entitlements.isPro, isTrue);
    expect(entitlements.basePlanId, 'monthly');
    expect(entitlements.subscriptionState, 'active');
    expect(entitlements.expiresAt, DateTime.utc(2026, 12, 17, 8).toLocal());
  });

  test("another account's purchase: final, with the server's message", () async {
    await expectLater(
      api((_) => json({
            'error': {
              'code': 409,
              'status': 'ALREADY_EXISTS',
              'message': 'This purchase belongs to a different Travelino account. '
                  'Sign in with that account to use it.',
              'reason': 'other_account',
            },
          }, 409)).verify(productId: 'trip_pass', purchaseToken: 't', kind: 'one_time'),
      throwsA(isA<BillingVerifyException>()
          .having((e) => e.isRetryable, 'isRetryable', isFalse)
          .having((e) => e.reason, 'reason', 'other_account')
          .having((e) => e.message, 'message', contains('different Travelino account'))),
    );
  });

  test('server busy, quota or offline: retried later', () async {
    await expectLater(
      api((_) => json({
            'error': {
              'code': 429,
              'status': 'RESOURCE_EXHAUSTED',
              'message': 'Too many purchase checks today. Please try again tomorrow.',
              'reason': 'quota_exceeded',
              'bucket': 'billing_verify',
              'scope': 'user',
            },
          }, 429)).verify(productId: 'travelino_pro', purchaseToken: 't', kind: 'subscription'),
      throwsA(isA<BillingVerifyException>()
          .having((e) => e.isRetryable, 'isRetryable', isTrue)),
    );
    await expectLater(
      api((_) => throw http.ClientException('connection refused'))
          .verify(productId: 'travelino_pro', purchaseToken: 't', kind: 'subscription'),
      throwsA(isA<BillingVerifyException>()
          .having((e) => e.isRetryable, 'isRetryable', isTrue)
          .having((e) => e.statusCode, 'statusCode', isNull)),
    );
  });

  test('signed out: nothing is sent, retried after sign-in', () async {
    useSignedOut();
    final billing = api((_) => json({}, 200));
    await expectLater(
      billing.verify(productId: 'travelino_pro', purchaseToken: 't', kind: 'subscription'),
      throwsA(isA<BillingVerifyException>()
          .having((e) => e.statusCode, 'statusCode', 401)
          .having((e) => e.isRetryable, 'isRetryable', isTrue)),
    );
    expect(requests, isEmpty);
  });

  test('the billing function URL comes from SUPABASE_URL', () {
    expect(ApiProxy.functionUri('billing').toString(),
        '$testSupabaseUrl/functions/v1/billing');
    expect(ApiProxy.baseUri.toString(), testProxyBase);
  });
}
