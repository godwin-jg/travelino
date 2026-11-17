import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/services/api_proxy.dart';
import '../billing_config.dart';
import 'entitlements.dart';

/// Reads the signed-in user's tier and today's usage from the database.
/// Both RPCs only ever describe the caller (auth.uid()).
class BillingRepository {
  BillingRepository(this._rpc);

  factory BillingRepository.supabase(SupabaseClient client) =>
      BillingRepository((function) async => await client.rpc(function));

  final Future<Object?> Function(String function) _rpc;

  /// `public.my_entitlements()`.
  Future<Entitlements> fetchEntitlements() async =>
      Entitlements.fromJson(await _rpc('my_entitlements'));

  /// `public.my_quota_status()`.
  Future<QuotaStatus> fetchQuotaStatus() async =>
      QuotaStatus.fromJson(await _rpc('my_quota_status'));
}

/// `POST ${SUPABASE_URL}/functions/v1/billing/verify`: the server checks a
/// Play purchase with Google, records it for the signed-in user, grants Pro,
/// acknowledges it (and consumes a Trip Pass), and answers with the user's
/// entitlements.
class BillingApi {
  BillingApi({
    http.Client? client,
    Uri Function()? functionUri,
    Future<Map<String, String>> Function()? authHeaders,
    this.timeout = const Duration(seconds: 30),
  })  : _client = client,
        _functionUri =
            functionUri ?? (() => ApiProxy.functionUri(BillingConfig.billingFunction)),
        _authHeaders = authHeaders ?? ApiProxy.authHeaders;

  final http.Client? _client;
  final Uri Function() _functionUri;
  final Future<Map<String, String>> Function() _authHeaders;
  final Duration timeout;

  static http.Client? _sharedClient;
  http.Client get _http => _client ?? (_sharedClient ??= http.Client());

  Future<Entitlements> verify({
    required String productId,
    required String purchaseToken,
    required String kind,
  }) async {
    final http.Response response;
    try {
      final base = _functionUri();
      final uri = base.replace(path: '${base.path}/verify');
      final headers = {
        ...await _authHeaders(),
        'Content-Type': 'application/json',
      };
      response = await _http
          .post(
            uri,
            headers: headers,
            body: jsonEncode({
              'product_id': productId,
              'purchase_token': purchaseToken,
              'kind': kind,
            }),
          )
          .timeout(timeout);
    } on ApiAuthException {
      throw const BillingVerifyException(
        'Sign in again to finish your purchase.',
        statusCode: 401,
        reason: 'unauthenticated',
      );
    } on TimeoutException {
      throw const BillingVerifyException(BillingVerifyException.offlineMessage);
    } on SocketException {
      throw const BillingVerifyException(BillingVerifyException.offlineMessage);
    } on http.ClientException {
      throw const BillingVerifyException(BillingVerifyException.offlineMessage);
    } on StateError catch (e) {
      // SUPABASE_URL missing: a build problem, not the user's.
      debugPrint('[Billing] verify not configured: ${e.message}');
      throw const BillingVerifyException(
        BillingVerifyException.genericMessage,
        reason: 'not_configured',
      );
    }

    if (response.statusCode >= 200 && response.statusCode < 300) {
      Object? body;
      try {
        body = jsonDecode(utf8.decode(response.bodyBytes));
      } catch (_) {
        body = null;
      }
      return Entitlements.fromJson(body);
    }
    throw BillingVerifyException.fromResponse(
      response.statusCode,
      response.bodyBytes,
    );
  }
}

/// The server could not (yet) confirm a purchase. [message] is user-facing.
class BillingVerifyException implements Exception {
  const BillingVerifyException(this.message, {this.statusCode, this.reason});

  /// Reads the function's Google-style error body
  /// `{"error":{"code","status","message","reason"}}`.
  factory BillingVerifyException.fromResponse(int statusCode, List<int> body) {
    String? message;
    String? reason;
    try {
      final decoded = jsonDecode(utf8.decode(body));
      final error = decoded is Map ? decoded['error'] : null;
      if (error is Map) {
        final m = error['message']?.toString().trim();
        if (m != null && m.isNotEmpty) message = m;
        reason = error['reason']?.toString();
      }
    } catch (_) {
      // Not JSON (a gateway error page): use the default message.
    }
    return BillingVerifyException(
      message ??
          (statusCode >= 500 || statusCode == 429
              ? offlineMessage
              : genericMessage),
      statusCode: statusCode,
      reason: reason,
    );
  }

  static const offlineMessage =
      "We couldn't confirm your purchase yet. We'll try again automatically.";
  static const genericMessage =
      "We couldn't confirm this purchase. If you were charged, Google Play "
      'refunds it automatically within 3 days unless it is confirmed.';

  final String message;

  /// Null for a network failure.
  final int? statusCode;
  final String? reason;

  /// Whether trying again later can succeed: network trouble, the server or
  /// Google being unavailable, or an expired session. Anything else is a
  /// final answer about this purchase (invalid, another account's, ...).
  bool get isRetryable {
    final code = statusCode;
    if (code == null) return true;
    if (reason == 'upstream_error' ||
        reason == 'upstream_limited' ||
        reason == 'not_configured' ||
        reason == 'unauthenticated') {
      return true;
    }
    return code >= 500 || code == 401 || code == 408 || code == 429;
  }

  @override
  String toString() => message;
}
