import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/router/back_navigation.dart';
import '../../../../core/services/analytics.dart';
import '../../../../core/ui/widgets/app_toast.dart';
import '../../billing_config.dart';
import '../../data/billing_service.dart';
import '../../data/entitlements.dart';
import '../providers/billing_providers.dart';
import '../widgets/quota_sheet.dart';

/// `/pro`: free vs Pro limits (from my_quota_status()), the Play prices
/// (localized by Play, never hard-coded), monthly / yearly / Trip Pass,
/// restore, manage subscription, terms and privacy.
class PaywallScreen extends ConsumerStatefulWidget {
  const PaywallScreen({super.key, this.source = 'direct'});

  /// Where the user came from, for analytics ('profile', 'quota_sheet').
  final String source;

  @override
  ConsumerState<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends ConsumerState<PaywallScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(Analytics.paywallViewed(source: widget.source));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final billing = ref.read(billingServiceProvider);
      unawaited(billing.start().then((_) {
        if (billing.state.offers.isEmpty) return billing.loadProducts();
      }));
      ref.read(entitlementsProvider.notifier).refresh();
      ref.read(quotaStatusProvider.notifier).refresh();
    });
  }

  Future<void> _refresh() async {
    final billing = ref.read(billingServiceProvider);
    await Future.wait([
      ref.read(entitlementsProvider.notifier).refresh(),
      ref.read(quotaStatusProvider.notifier).refresh(),
      if (billing.isSupported && billing.state.offers.isEmpty)
        billing.loadProducts(),
    ]);
  }

  void _buy(StoreOfferKind kind) {
    unawaited(Analytics.purchaseStarted(option: switch (kind) {
      StoreOfferKind.monthly => 'monthly',
      StoreOfferKind.yearly => 'yearly',
      StoreOfferKind.tripPass => 'trip_pass',
    }));
    unawaited(ref.read(billingServiceProvider).buy(kind));
  }

  Future<void> _open(Uri uri) async {
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && mounted) context.showErrorToast('Could not open link');
    } catch (_) {
      if (mounted) context.showErrorToast('Could not open link');
    }
  }

  @override
  Widget build(BuildContext context) {
    final billing = ref.watch(billingServiceProvider);
    final state = billing.state;
    final entitlements = ref.watch(entitlementsProvider).valueOrNull;
    final quotaAsync = ref.watch(quotaStatusProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final subscribed = entitlements?.isPro == true && entitlements!.isSubscription;

    return BackToFallback(
      fallback: '/profile',
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => popOrGo(context, '/profile'),
          ),
          title: const Text('Travelino Pro'),
        ),
        body: RefreshIndicator(
          onRefresh: _refresh,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              _StatusHeader(entitlements: entitlements),
              if (entitlements?.hasPaymentProblem == true ||
                  entitlements?.isPaused == true) ...[
                const SizedBox(height: 12),
                _Notice(
                  icon: Icons.credit_card_off_outlined,
                  text: entitlements!.isPaused
                      ? 'Your subscription is paused. Resume it in Google Play '
                          'whenever you like.'
                      : entitlements.isPro
                          ? "Google Play couldn't renew your subscription. Update "
                              'your payment method to keep Pro.'
                          : 'Your subscription is on hold because of a payment '
                              'problem. Fix it in Google Play to get Pro back.',
                  action: TextButton(
                    onPressed: () => _open(BillingConfig.manageSubscriptionsUri(
                      productId: BillingConfig.proSubscriptionId,
                    )),
                    child: const Text('Open Google Play'),
                  ),
                ),
              ],
              if (state.hasPending) ...[
                const SizedBox(height: 12),
                const _Notice(
                  icon: Icons.hourglass_top_rounded,
                  text: 'Payment pending. Pro turns on as soon as Google Play '
                      'confirms it.',
                ),
              ],
              const SizedBox(height: 20),
              _LimitsTable(
                quota: quotaAsync.valueOrNull,
                loading: quotaAsync.isLoading && !quotaAsync.hasValue,
                isPro: entitlements?.isPro == true,
              ),
              const SizedBox(height: 24),
              if (!state.supported)
                const _Notice(
                  icon: Icons.info_outline_rounded,
                  text: "Purchases aren't available on this device.",
                )
              else if (subscribed)
                _SubscribedCard(
                  entitlements: entitlements,
                  onManage: () => _open(BillingConfig.manageSubscriptionsUri(
                    productId: BillingConfig.proSubscriptionId,
                  )),
                )
              else
                _Offers(
                  state: state,
                  onBuy: _buy,
                  onRetry: () => billing.loadProducts(),
                ),
              if (state.verifying) ...[
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text('Confirming your purchase…', style: theme.textTheme.bodySmall),
                  ],
                ),
              ],
              if (state.supported) ...[
                const SizedBox(height: 16),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: state.busy ? null : () => billing.restore(),
                      icon: state.restoring
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.restore_rounded, size: 18),
                      label: const Text('Restore purchases'),
                    ),
                    TextButton.icon(
                      onPressed: () => _open(BillingConfig.manageSubscriptionsUri(
                        productId: subscribed ? BillingConfig.proSubscriptionId : null,
                      )),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('Manage subscription'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Payment is charged to your Google Play account. '
                  'Subscriptions renew automatically until you cancel; cancel '
                  "anytime in Google Play and Pro stays on until the end of "
                  "the period you've paid for. The Trip Pass is a one-time "
                  'purchase. Prices are set by Google Play in your currency.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: () => _open(BillingConfig.termsUri),
                    child: const Text('Terms of Service'),
                  ),
                  TextButton(
                    onPressed: () => _open(BillingConfig.privacyUri),
                    child: const Text('Privacy Policy'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusHeader extends StatelessWidget {
  const _StatusHeader({required this.entitlements});

  final Entitlements? entitlements;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final e = entitlements;
    final pro = e?.isPro == true;
    final String title;
    final String subtitle;
    if (pro) {
      final until = e!.expiresAt;
      if (e.isTripPass) {
        title = 'Trip Pass active';
        subtitle = until == null
            ? 'You have Pro limits.'
            : 'Pro limits until ${DateFormat.yMMMd().add_jm().format(until)}.';
      } else {
        title = "You're on Travelino Pro";
        final plan = switch (e.basePlanId) {
          BillingConfig.monthlyBasePlanId => 'Monthly plan',
          BillingConfig.yearlyBasePlanId => 'Yearly plan',
          _ => null,
        };
        final date = until == null ? null : DateFormat.yMMMd().format(until);
        subtitle = [
          ?plan,
          if (date != null) e.autoRenewing ? 'Renews on $date' : 'Active until $date',
        ].join(' · ');
      }
    } else {
      title = 'Plan more trips, explore further';
      subtitle = 'More AI trip plans, searches and routes every day.';
    }

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            colorScheme.primaryContainer.withAlpha(160),
            colorScheme.tertiaryContainer.withAlpha(90),
          ],
        ),
      ),
      child: Row(
        children: [
          Icon(
            pro ? Icons.verified_rounded : Icons.workspace_premium_rounded,
            size: 40,
            color: colorScheme.primary,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                if (subtitle.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(subtitle, style: theme.textTheme.bodyMedium),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LimitsTable extends StatelessWidget {
  const _LimitsTable({
    required this.quota,
    required this.loading,
    required this.isPro,
  });

  final QuotaStatus? quota;
  final bool loading;
  final bool isPro;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    if (loading) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final rows = [
      for (final bucket in QuotaLabels.paywallBuckets) ?quota?[bucket],
    ].where((q) => q.freeDaily != null).toList();
    if (rows.isEmpty) {
      return Text(
        "Today's limits couldn't be loaded. Pull down to try again.",
        textAlign: TextAlign.center,
        style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
      );
    }

    final header = theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800);
    TextStyle? column(bool mine) => theme.textTheme.bodyLarge?.copyWith(
          fontWeight: mine ? FontWeight.w800 : FontWeight.w500,
          color: mine ? colorScheme.primary : null,
        );

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: colorScheme.outlineVariant.withAlpha(120)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text('Every day', style: header)),
              SizedBox(width: 64, child: Text('Free', textAlign: TextAlign.end, style: header)),
              SizedBox(width: 64, child: Text('Pro', textAlign: TextAlign.end, style: header)),
            ],
          ),
          const Divider(height: 20),
          for (final q in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(QuotaLabels.titleOf(q.bucket), style: theme.textTheme.bodyMedium),
                        if (q.used > 0)
                          Text(
                            '${q.used} of ${q.effectiveLimit} used today',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                  SizedBox(
                    width: 64,
                    child: Text('${q.freeDaily}', textAlign: TextAlign.end, style: column(!isPro)),
                  ),
                  SizedBox(
                    width: 64,
                    child: Text('${q.proDaily}', textAlign: TextAlign.end, style: column(isPro)),
                  ),
                ],
              ),
            ),
          const SizedBox(height: 4),
          Text(
            'Limits reset at midnight UTC.',
            style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _Offers extends StatelessWidget {
  const _Offers({required this.state, required this.onBuy, required this.onRetry});

  final BillingState state;
  final void Function(StoreOfferKind kind) onBuy;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final offers = state.offers;
    if (offers.isEmpty) {
      if (state.loadingProducts ||
          (state.storeAvailable == null && state.productsError == null)) {
        return const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      return Column(
        children: [
          Text(
            state.productsError ?? BillingMessages.pricesUnavailable,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 8),
          if (state.storeAvailable != false)
            OutlinedButton(onPressed: onRetry, child: const Text('Try again')),
        ],
      );
    }

    final monthly = offers[StoreOfferKind.monthly];
    final yearly = offers[StoreOfferKind.yearly];
    final pass = offers[StoreOfferKind.tripPass];
    final saving = yearlySavingPercent(monthly: monthly, yearly: yearly);

    Widget card(StoreOffer offer, {String? badge, bool highlight = false}) => _OfferCard(
          offer: offer,
          badge: badge,
          highlight: highlight,
          busy: state.purchasing == offer.kind,
          enabled: !state.busy,
          onBuy: () => onBuy(offer.kind),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (yearly != null)
          card(yearly, highlight: true, badge: saving == null ? 'Best value' : 'Save $saving%'),
        if (monthly != null) ...[
          const SizedBox(height: 12),
          card(monthly),
        ],
        if (pass != null) ...[
          const SizedBox(height: 12),
          card(pass),
        ],
      ],
    );
  }
}

/// How much cheaper a year is than 12 months, in whole percent (null unless
/// both are known in the same currency and it's at least 5%).
int? yearlySavingPercent({StoreOffer? monthly, StoreOffer? yearly}) {
  final m = monthly?.priceMicros;
  final y = yearly?.priceMicros;
  if (m == null || y == null || m <= 0) return null;
  if (monthly!.currencyCode != yearly!.currencyCode) return null;
  if (monthly.billingPeriod != 'P1M' || yearly.billingPeriod != 'P1Y') return null;
  final percent = ((1 - y / (m * 12)) * 100).floor();
  return percent >= 5 ? percent : null;
}

/// "month", "year", "3 months" for an ISO 8601 period.
String periodLabel(String? period) {
  final match = RegExp(r'^P(\d+)([DWMY])$').firstMatch(period ?? '');
  if (match == null) return '';
  final count = int.parse(match.group(1)!);
  final unit = switch (match.group(2)) {
    'D' => 'day',
    'W' => 'week',
    'M' => 'month',
    _ => 'year',
  };
  return count == 1 ? unit : '$count ${unit}s';
}

class _OfferCard extends StatelessWidget {
  const _OfferCard({
    required this.offer,
    required this.onBuy,
    required this.busy,
    required this.enabled,
    this.badge,
    this.highlight = false,
  });

  final StoreOffer offer;
  final VoidCallback onBuy;
  final bool busy;
  final bool enabled;
  final String? badge;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final period = periodLabel(offer.billingPeriod);
    final String title;
    final String detail;
    switch (offer.kind) {
      case StoreOfferKind.monthly:
        title = 'Monthly';
        detail = 'Billed every ${period.isEmpty ? 'month' : period}. Cancel anytime.';
      case StoreOfferKind.yearly:
        title = 'Yearly';
        detail = 'Billed every ${period.isEmpty ? 'year' : period}. Cancel anytime.';
      case StoreOfferKind.tripPass:
        final name = offer.title?.trim();
        title = name == null || name.isEmpty ? 'Trip Pass' : name;
        final description = offer.description?.trim();
        detail = description == null || description.isEmpty
            ? 'Pro limits for ${BillingConfig.tripPassDays} days. One-time '
                'purchase; buying another while one is active adds to it.'
            : description;
    }
    final price = offer.isSubscription && period.isNotEmpty
        ? '${offer.price} / $period'
        : offer.price;

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        color: highlight ? colorScheme.primaryContainer.withAlpha(60) : null,
        border: Border.all(
          color: highlight ? colorScheme.primary : colorScheme.outlineVariant.withAlpha(140),
          width: highlight ? 1.5 : 1,
        ),
      ),
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (badge != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: colorScheme.primary,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          badge!,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.onPrimary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(price, style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  detail,
                  style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          FilledButton(
            onPressed: enabled ? onBuy : null,
            child: busy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(offer.isSubscription ? 'Subscribe' : 'Buy'),
          ),
        ],
      ),
    );
  }
}

class _SubscribedCard extends StatelessWidget {
  const _SubscribedCard({required this.entitlements, required this.onManage});

  final Entitlements entitlements;
  final VoidCallback onManage;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          entitlements.autoRenewing
              ? 'Your subscription renews automatically. Change or cancel it in Google Play.'
              : 'Your subscription is canceled and stays active until the date above. Resubscribe in Google Play.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 12),
        FilledButton.tonalIcon(
          onPressed: onManage,
          icon: const Icon(Icons.open_in_new_rounded),
          label: const Text('Manage in Google Play'),
        ),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        color: colorScheme.surfaceContainerHighest.withAlpha(90),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: colorScheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text, style: theme.textTheme.bodyMedium),
                ?action,
              ],
            ),
          ),
        ],
      ),
    );
  }
}
