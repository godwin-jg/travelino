import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../billing_config.dart';

// Server JSON is read tolerantly: a renamed or missing column degrades to a
// default instead of throwing in build.

bool _bool(Object? v) =>
    v == true ||
    (v is num && v != 0) ||
    (v is String && const {'true', 't', '1'}.contains(v.trim().toLowerCase()));

int? _int(Object? v) =>
    v is num ? v.toInt() : (v == null ? null : num.tryParse('$v'.trim())?.toInt());

String? _str(Object? v) {
  final s = v?.toString().trim();
  return s == null || s.isEmpty ? null : s;
}

DateTime? _time(Object? v) {
  final s = _str(v);
  return s == null ? null : DateTime.tryParse(s)?.toLocal();
}

/// The first value of [json] under any of [keys].
Object? _pick(Map<dynamic, dynamic> json, List<String> keys) {
  for (final key in keys) {
    if (json.containsKey(key) && json[key] != null) return json[key];
  }
  return null;
}

/// The single row an RPC returned: a `returns table` function answers with
/// a list of rows, a `returns json` one with the object itself.
Map<dynamic, dynamic>? _row(Object? json) {
  if (json is List) {
    return json.whereType<Map<dynamic, dynamic>>().firstOrNull;
  }
  if (json is Map) {
    final nested = json['entitlements'];
    if (nested is Map) return nested;
    if (nested is List) return _row(nested);
    return json;
  }
  return null;
}

/// What `public.my_entitlements()` (and `POST billing/verify`) report. The
/// server decides; the app never grants Pro on its own.
@immutable
class Entitlements {
  const Entitlements({
    required this.isPro,
    this.source,
    this.expiresAt,
    this.autoRenewing = false,
    this.productId,
    this.basePlanId,
    this.subscriptionState,
  });

  static const free = Entitlements(isPro: false);

  final bool isPro;

  /// `subscription`, `trip_pass` or `promo`.
  final String? source;

  /// When Pro ends (local time); null for no end date.
  final DateTime? expiresAt;
  final bool autoRenewing;
  final String? productId;

  /// `monthly` / `yearly` when the server reports it (optional column).
  final String? basePlanId;

  /// The user's most relevant Play subscription state, even when it grants
  /// nothing (`grace`, `on_hold`, `paused`, ...); null if they never
  /// subscribed.
  final String? subscriptionState;

  bool get isSubscription => source == 'subscription';
  bool get isTripPass => source == 'trip_pass';

  /// A renewal payment failed: Pro continues for now (grace) or is held
  /// until the payment is fixed in Google Play.
  bool get hasPaymentProblem =>
      subscriptionState == 'grace' || subscriptionState == 'on_hold';
  bool get isPaused => !isPro && subscriptionState == 'paused';

  factory Entitlements.fromJson(Object? json) {
    final row = _row(json);
    if (row == null) return free;
    return Entitlements(
      isPro: _bool(row['is_pro']),
      source: _str(row['source']),
      expiresAt: _time(row['expires_at']),
      autoRenewing: _bool(row['auto_renewing']),
      productId: _str(row['product_id']),
      basePlanId: _str(row['base_plan_id']),
      subscriptionState: _str(row['subscription_state'])?.toLowerCase(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Entitlements &&
      other.isPro == isPro &&
      other.source == source &&
      other.expiresAt == expiresAt &&
      other.autoRenewing == autoRenewing &&
      other.productId == productId &&
      other.basePlanId == basePlanId &&
      other.subscriptionState == subscriptionState;

  @override
  int get hashCode => Object.hash(isPro, source, expiresAt, autoRenewing,
      productId, basePlanId, subscriptionState);

  @override
  String toString() =>
      'Entitlements(isPro: $isPro, source: $source, expiresAt: $expiresAt)';
}

/// One bucket of `public.my_quota_status()`: today's (UTC) usage and the
/// daily limits.
@immutable
class BucketQuota {
  const BucketQuota({
    required this.bucket,
    required this.used,
    required this.limit,
    this.bonus = 0,
    this.bonusCap = 0,
    this.freeLimit,
    this.proLimit,
    this.resetsAt,
    this.effectiveLimitOverride,
  });

  final String bucket;
  final int used;

  /// The limit for the user's current tier, without today's bonus units.
  final int limit;

  /// Units added today by rewarded ads.
  final int bonus;

  /// Most bonus units a day (0 when the bucket takes none).
  final int bonusCap;
  final int? freeLimit;

  /// The Pro limit; null means the same as free.
  final int? proLimit;
  final DateTime? resetsAt;

  /// The server's own total, when it reports one (`effective_limit`).
  final int? effectiveLimitOverride;

  int get effectiveLimit => effectiveLimitOverride ?? limit + bonus;
  int get remaining => math.max(0, effectiveLimit - used);

  /// Free and Pro limits as the paywall shows them.
  int? get freeDaily => freeLimit;
  int? get proDaily => proLimit ?? freeLimit;

  /// Whether Pro gives more of this bucket than free.
  bool get proRaisesLimit {
    final free = freeLimit;
    final pro = proDaily;
    return free != null && pro != null && pro > free;
  }

  /// Whether another rewarded ad can still add a unit today.
  bool get bonusAvailable => bonus < bonusCap;

  factory BucketQuota.fromJson(Map<dynamic, dynamic> json, {String? bucket}) {
    final name = _str(json['bucket']) ?? bucket ?? '';
    final bonusCap = _int(_pick(json, const [
      'bonus_cap',
      'bonus_max',
      'max_bonus',
      'bonus_limit',
      'ad_bonus_cap',
    ]));
    return BucketQuota(
      bucket: name,
      used: _int(_pick(json, const ['used', 'user_used', 'used_today', 'units'])) ??
          0,
      limit: _int(_pick(json, const [
            'limit',
            'user_limit',
            'daily_limit',
            'tier_limit',
          ])) ??
          0,
      bonus: _int(_pick(json, const ['bonus', 'bonus_units', 'bonus_today'])) ??
          0,
      bonusCap: bonusCap ??
          (name == AdsConfig.bonusBucket ? AdsConfig.defaultDailyBonusCap : 0),
      freeLimit: _int(_pick(json, const ['free_limit', 'per_user_daily'])),
      proLimit: _int(_pick(json, const ['pro_limit', 'per_user_daily_pro'])),
      resetsAt: _time(json['resets_at']),
      effectiveLimitOverride:
          _int(_pick(json, const ['effective_limit', 'total_limit'])),
    );
  }
}

/// All buckets of `public.my_quota_status()`.
@immutable
class QuotaStatus {
  const QuotaStatus(this.buckets);

  static const empty = QuotaStatus({});

  final Map<String, BucketQuota> buckets;

  BucketQuota? operator [](String bucket) => buckets[bucket];

  bool get isEmpty => buckets.isEmpty;

  /// Accepts rows (`returns table`), `{"buckets": [...]}`, or an object keyed
  /// by bucket name.
  factory QuotaStatus.fromJson(Object? json) {
    final result = <String, BucketQuota>{};
    void addRows(Iterable<dynamic> rows) {
      for (final row in rows.whereType<Map<dynamic, dynamic>>()) {
        final quota = BucketQuota.fromJson(row);
        if (quota.bucket.isNotEmpty) result[quota.bucket] = quota;
      }
    }

    if (json is List) {
      addRows(json);
    } else if (json is Map) {
      final nested = json['buckets'];
      if (nested is List) {
        addRows(nested);
      } else {
        json.forEach((key, value) {
          if (value is Map) {
            final quota = BucketQuota.fromJson(value, bucket: '$key');
            if (quota.bucket.isNotEmpty) result[quota.bucket] = quota;
          }
        });
      }
    }
    return QuotaStatus(Map.unmodifiable(result));
  }
}
