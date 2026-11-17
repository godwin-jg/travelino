import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../../core/ui/widgets/app_toast.dart';
import '../../billing_config.dart';
import '../providers/billing_providers.dart';

/// Profile's "Travelino Pro" entry: the user's plan and today's AI trip
/// plans, opening `/pro`. Shown where Play purchases work, or to anyone on
/// Pro (e.g. a promo), so other platforms never get a store-less upsell.
class ProProfileTile extends ConsumerWidget {
  const ProProfileTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final supported = ref.watch(
      billingServiceProvider.select((billing) => billing.isSupported),
    );
    final entitlements = ref.watch(entitlementsProvider).valueOrNull;
    final plans = ref.watch(quotaStatusProvider).valueOrNull?[AdsConfig.bonusBucket];
    final pro = entitlements?.isPro == true;
    if (!supported && !pro) return const SizedBox.shrink();

    final colorScheme = Theme.of(context).colorScheme;
    final String subtitle;
    if (entitlements?.hasPaymentProblem == true) {
      subtitle = pro
          ? 'Active · payment problem, update it in Google Play'
          : 'On hold · fix your payment in Google Play';
    } else if (pro) {
      final until = entitlements!.expiresAt;
      final date = until == null ? null : DateFormat.MMMd().format(until);
      subtitle = entitlements.isTripPass
          ? (date == null ? 'Trip Pass active' : 'Trip Pass active until $date')
          : date == null
              ? 'Active'
              : entitlements.autoRenewing
                  ? 'Active · renews $date'
                  : 'Active until $date';
    } else if (plans != null && plans.effectiveLimit > 0) {
      subtitle = '${plans.remaining} of ${plans.effectiveLimit} AI trip plans '
          'left today · Get more with Pro';
    } else {
      subtitle = 'More AI trip plans and searches every day';
    }

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        leading: Icon(
          pro ? Icons.verified_rounded : Icons.workspace_premium_outlined,
          size: 22,
          color: colorScheme.primary,
        ),
        title: const Text('Travelino Pro'),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right_rounded),
        onTap: () => context.push('/pro?source=profile'),
      ),
    );
  }
}

/// Opens Google's UMP privacy options form; only shown when UMP says the
/// entry point is required (GDPR and US state regulations).
class AdPrivacyOptionsTile extends ConsumerWidget {
  const AdPrivacyOptionsTile({super.key, this.leadingDivider = false});

  /// Draws a divider above the tile (inside a list card) when it is shown.
  final bool leadingDivider;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final consent = ref.watch(adsConsentProvider);
    if (!consent.state.privacyOptionsRequired) return const SizedBox.shrink();
    final colorScheme = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (leadingDivider) const Divider(height: 1),
        ListTile(
          leading: Icon(Icons.shield_outlined, size: 20, color: colorScheme.onSurfaceVariant),
          title: const Text('Privacy options'),
          subtitle: const Text('Choose how ads may use your data'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () async {
            try {
              await consent.showPrivacyOptions();
            } catch (_) {
              if (context.mounted) {
                context.showErrorToast(
                  "Privacy options couldn't be opened. Please try again.",
                );
              }
            }
          },
        ),
      ],
    );
  }
}
