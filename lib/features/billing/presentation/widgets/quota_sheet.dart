import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../core/services/api_proxy.dart';
import '../../billing_config.dart';
import '../../data/entitlements.dart';

/// Quota buckets as users read them.
abstract final class QuotaLabels {
  static String of(String bucket) => switch (bucket) {
        'ai_plans' => 'AI trip plans',
        'gemini_heavy' => 'AI plan requests',
        'gemini_light' => 'AI suggestions',
        'places_nearby' => 'place searches',
        'places_details' => 'place details',
        'places_autocomplete' => 'search suggestions',
        'place_photo' => 'place photos',
        'directions' => 'route calculations',
        'distance_matrix' => 'travel-time checks',
        'geocode' => 'location lookups',
        'unsplash' => 'cover photos',
        _ => 'uses of this feature',
      };

  static String titleOf(String bucket) {
    final label = of(bucket);
    return label[0].toUpperCase() + label.substring(1);
  }

  /// The paywall's comparison rows, in this order (those the server lists).
  static const paywallBuckets = [
    'ai_plans',
    'places_nearby',
    'directions',
    'places_details',
    'places_autocomplete',
    'geocode',
    'distance_matrix',
    'place_photo',
    'gemini_light',
  ];

  /// Background image loads: running out there never opens a sheet (the
  /// images fall back to placeholders), and Pro doesn't raise Unsplash.
  static const silentBuckets = {'place_photo', 'unsplash'};

  /// "5:30 AM" in local time for the next reset ([resetsAt], or the next
  /// midnight UTC).
  static String resetTime(DateTime? resetsAt, {DateTime? now}) {
    final at = resetsAt ?? nextUtcMidnight(now ?? DateTime.now());
    return DateFormat.jm().format(at.toLocal());
  }

  static DateTime nextUtcMidnight(DateTime now) {
    final utc = now.toUtc();
    return DateTime.utc(utc.year, utc.month, utc.day).add(const Duration(days: 1));
  }
}

enum QuotaPromptVariant { upgrade, plain }

/// What the sheet says for one quota refusal.
@immutable
class QuotaPrompt {
  const QuotaPrompt({
    required this.bucket,
    required this.scope,
    required this.variant,
    required this.title,
    required this.message,
    required this.footnote,
    this.offerAd = false,
  });

  /// Travelino-wide limit (or the kill switch): nothing the user can do.
  factory QuotaPrompt.global(ApiQuotaExceededException e) => QuotaPrompt(
        bucket: e.bucket,
        scope: e.scope,
        variant: QuotaPromptVariant.plain,
        title: 'Travelino is busy right now',
        message: 'Please try again in a little while.',
        footnote: 'Daily limits reset at midnight UTC '
            '(${QuotaLabels.resetTime(e.resetsAt)} your time).',
      );

  /// The user's own limit, without an upgrade pitch ([pro]: on Pro).
  factory QuotaPrompt.plain(
    ApiQuotaExceededException e, {
    required bool pro,
    bool offerAd = false,
  }) {
    final label = QuotaLabels.of(e.bucket);
    return QuotaPrompt(
      bucket: e.bucket,
      scope: e.scope,
      variant: QuotaPromptVariant.plain,
      title: "You've reached today's limit",
      message: pro
          ? "You've used all of today's $label on Travelino Pro."
          : "You've used all of today's $label.",
      footnote: 'It resets at midnight UTC '
          '(${QuotaLabels.resetTime(e.resetsAt)} your time).',
      offerAd: offerAd,
    );
  }

  /// A free user's limit: Pro raises it.
  factory QuotaPrompt.upgrade(
    ApiQuotaExceededException e, {
    BucketQuota? quota,
    bool offerAd = false,
  }) {
    final label = QuotaLabels.of(e.bucket);
    final free = quota?.freeDaily;
    final pro = quota?.proDaily;
    return QuotaPrompt(
      bucket: e.bucket,
      scope: e.scope,
      variant: QuotaPromptVariant.upgrade,
      title: e.bucket == AdsConfig.bonusBucket
          ? "You've used today's free AI trip plans"
          : "You've reached today's free limit",
      message: free != null && pro != null && pro > free
          ? 'Free accounts get $free $label a day. Travelino Pro gives you '
              '$pro.'
          : 'Travelino Pro gives you more $label every day.',
      footnote: 'Free limits reset at midnight UTC '
          '(${QuotaLabels.resetTime(e.resetsAt)} your time).',
      offerAd: offerAd,
    );
  }

  final String bucket;
  final String scope;
  final QuotaPromptVariant variant;
  final String title;
  final String message;
  final String footnote;

  /// Offer "Watch an ad for 1 more plan".
  final bool offerAd;
}

/// Decides what to show for a quota refusal, and makes sure only one sheet
/// is ever open: refusals that arrive while one is showing (or being
/// prepared) are dropped, and the same refusal isn't shown again within
/// [cooldown] after its sheet closed (a burst of parallel searches, or
/// in-flight requests finishing).
class QuotaPromptController {
  QuotaPromptController({
    required this.isPro,
    required this.quotaFor,
    required this.adsAvailable,
    required this.present,
    this.canUpgrade = _always,
    this.cooldown = const Duration(seconds: 30),
    this.lookupTimeout = const Duration(seconds: 4),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Whether the user is Pro; null when unknown.
  final Future<bool?> Function() isPro;

  /// Today's quota for a bucket (fresh), or null.
  final Future<BucketQuota?> Function(String bucket) quotaFor;

  /// Whether a rewarded ad could be offered on this device.
  final bool Function() adsAvailable;

  /// Whether Pro can be bought here (Play billing); otherwise free users get
  /// the plain message (still with the ad offer).
  final bool Function() canUpgrade;

  static bool _always() => true;

  /// Shows [QuotaPrompt]; completes when the sheet (and whatever it led to)
  /// is done.
  final Future<void> Function(QuotaPrompt prompt) present;

  final Duration cooldown;
  final Duration lookupTimeout;
  final DateTime Function() _now;

  bool _active = false;
  final _closedAt = <String, DateTime>{};

  bool get isShowing => _active;

  Future<void> handle(ApiQuotaExceededException e) async {
    if (_active || QuotaLabels.silentBuckets.contains(e.bucket)) return;
    final key = '${e.bucket}|${e.isGlobal ? 'global' : 'user'}';
    final closed = _closedAt[key];
    if (closed != null && _now().difference(closed) < cooldown) return;
    _active = true;
    try {
      await present(await promptFor(e));
    } catch (error) {
      debugPrint('[Quota] showing the limit sheet failed: ${error.runtimeType}');
    } finally {
      _closedAt[key] = _now();
      _active = false;
    }
  }

  /// Global limits and Pro users get the plain message; free users the
  /// upgrade (with the ad offer for AI trip plans while today's ad bonus
  /// isn't used up). Unknown tier: plain, so Pro is never pitched to a Pro
  /// user.
  Future<QuotaPrompt> promptFor(ApiQuotaExceededException e) async {
    if (e.isGlobal) return QuotaPrompt.global(e);
    var pro = switch (e.tier) { 'pro' => true, 'free' => false, _ => null };
    pro ??= await _orNull(isPro());
    if (pro != false) return QuotaPrompt.plain(e, pro: pro == true);
    final quota = await _orNull(quotaFor(e.bucket));
    final offerAd = e.bucket == AdsConfig.bonusBucket &&
        quota != null &&
        quota.bonusAvailable &&
        adsAvailable();
    final proHelps =
        quota == null || quota.freeLimit == null || quota.proRaisesLimit;
    if (!proHelps || !canUpgrade()) {
      return QuotaPrompt.plain(e, pro: false, offerAd: offerAd);
    }
    return QuotaPrompt.upgrade(e, quota: quota, offerAd: offerAd);
  }

  Future<T?> _orNull<T>(Future<T?> future) async {
    try {
      return await future.timeout(lookupTimeout);
    } catch (_) {
      return null;
    }
  }
}

enum QuotaSheetAction { upgrade, watchAd }

Future<QuotaSheetAction?> showQuotaSheet(
  BuildContext context,
  QuotaPrompt prompt,
) =>
    showModalBottomSheet<QuotaSheetAction>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => QuotaSheet(prompt: prompt),
    );

class QuotaSheet extends StatelessWidget {
  const QuotaSheet({super.key, required this.prompt});

  final QuotaPrompt prompt;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final upgrade = prompt.variant == QuotaPromptVariant.upgrade;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              upgrade ? Icons.workspace_premium_rounded : Icons.hourglass_bottom_rounded,
              size: 40,
              color: colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              prompt.title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            Text(
              prompt.message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 6),
            Text(
              prompt.footnote,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            if (upgrade) ...[
              FilledButton.icon(
                onPressed: () =>
                    Navigator.of(context).pop(QuotaSheetAction.upgrade),
                icon: const Icon(Icons.workspace_premium_outlined),
                label: const Text('See Travelino Pro'),
              ),
              const SizedBox(height: 8),
            ],
            if (prompt.offerAd) ...[
              OutlinedButton.icon(
                onPressed: () =>
                    Navigator.of(context).pop(QuotaSheetAction.watchAd),
                icon: const Icon(Icons.ondemand_video_rounded),
                label: const Text('Watch an ad for 1 more plan'),
              ),
              const SizedBox(height: 4),
            ],
            if (upgrade || prompt.offerAd)
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Not now'),
              )
            else
              FilledButton.tonal(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('OK'),
              ),
          ],
        ),
      ),
    );
  }
}
