import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../core/services/analytics.dart';
import '../../../../core/ui/widgets/app_toast.dart';
import '../../data/affiliate_partners.dart';
import '../providers/billing_providers.dart';

/// "Find stays" / "Book tickets & tours" under a plan event, built from the
/// enabled `affiliate_partners` rows that serve the trip's destination
/// country (global partners only while it's unknown), with the partner's
/// disclosure. Renders nothing when no partner applies. Links open in the
/// external browser (or the partner's app).
class AffiliateLinksRow extends ConsumerWidget {
  const AffiliateLinksRow({
    super.key,
    required this.kind,
    required this.target,
    required this.destination,
    this.showRail = true,
    this.leadingInset = 62,
  });

  final AffiliateKind kind;
  final AffiliateLinkTarget target;

  /// The trip's destination, for partners limited to some countries.
  final ({double lat, double lng}) destination;

  /// Continues the timeline rail beside the row (false after the last event).
  final bool showRail;

  /// Width of the time column and its gap in the timeline card.
  final double leadingInset;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final partners = ref.watch(affiliatePartnersProvider).valueOrNull ?? const [];
    final ofKind = [for (final p in partners) if (p.kinds.contains(kind)) p];
    if (ofKind.isEmpty) return const SizedBox.shrink();
    // Only look the country up when some partner depends on it.
    final country = ofKind.any((p) => !p.isGlobal)
        ? ref.watch(destinationCountryProvider(destination)).valueOrNull
        : null;
    final links = [
      for (final partner
          in AffiliateLinks.select(ofKind, kind: kind, countryCode: country))
        if (AffiliateLinks.forPartner(partner, target) case final uri?)
          (partner: partner, uri: uri),
    ];
    if (links.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final first = links.first.partner;
    final disclosure = links.length == 1
        ? '${first.displayName} · ${first.disclosureText}'
        : first.disclosureText;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(width: leadingInset),
          SizedBox(
            width: 28,
            child: showRail
                ? Center(
                    child: Container(
                      width: 2,
                      color: colorScheme.outlineVariant.withAlpha(90),
                    ),
                  )
                : null,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: () => links.length == 1
                        ? _open(context, links.first.partner, links.first.uri)
                        : _choose(context, links),
                    icon: Icon(
                      kind == AffiliateKind.stay
                          ? Icons.hotel_outlined
                          : Icons.local_activity_outlined,
                      size: 18,
                    ),
                    label: Text(
                      kind == AffiliateKind.stay
                          ? 'Find stays'
                          : 'Book tickets & tours',
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      disclosure,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _choose(
    BuildContext context,
    List<({AffiliatePartner partner, Uri uri})> links,
  ) async {
    final picked = await showModalBottomSheet<({AffiliatePartner partner, Uri uri})>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                kind == AffiliateKind.stay ? 'Find stays' : 'Book tickets & tours',
                style: Theme.of(sheetContext).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
            ),
            for (final link in links)
              ListTile(
                title: Text(link.partner.displayName),
                subtitle: Text(link.partner.disclosureText),
                trailing: const Icon(Icons.open_in_new_rounded, size: 18),
                onTap: () => Navigator.of(sheetContext).pop(link),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (picked != null && context.mounted) {
      await _open(context, picked.partner, picked.uri);
    }
  }

  Future<void> _open(BuildContext context, AffiliatePartner partner, Uri uri) async {
    unawaited(Analytics.affiliateLinkOpened(partner: partner.partner, kind: kind.name));
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened && context.mounted) context.showErrorToast('Could not open link');
    } catch (_) {
      if (context.mounted) context.showErrorToast('Could not open link');
    }
  }
}

/// The search text for a stay link from a hotel event title: "Overnight in
/// Udaipur" → "Udaipur", "Check in at Taj Lake Palace" → "Taj Lake Palace".
/// Anything else is kept as it is.
String stayQueryFromTitle(String title) {
  final trimmed = title.trim();
  for (final prefix in _stayPrefixes) {
    final match = prefix.firstMatch(trimmed);
    if (match != null) {
      final rest = trimmed.substring(match.end).trim();
      if (rest.isNotEmpty) return rest;
    }
  }
  return trimmed;
}

final _stayPrefixes = [
  RegExp(r'^check[\s-]?in\s*(?:at|to|:|-|–)\s*', caseSensitive: false),
  RegExp(r'^overnight(?:\s+stay)?\s+(?:in|at|near)\s+', caseSensitive: false),
  RegExp(r'^stay(?:\s+overnight)?\s+(?:in|at|near)\s+', caseSensitive: false),
  RegExp(r'^(?:hotel|night)(?:\s+stay)?\s+(?:in|at|near)\s+', caseSensitive: false),
];
