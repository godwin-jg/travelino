import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/plans/data/plan_adoption_service.dart';
import 'package:travelino/features/plans/data/plan_template.dart';
import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';

/// Read-only preview of a curated plan. Renders from the template's cached
/// `ai_itinerary` and offers a single "Use this plan" CTA that clones it into
/// the user's own trip and opens trip detail.
class PlanTemplateDetailScreen extends ConsumerStatefulWidget {
  const PlanTemplateDetailScreen({
    super.key,
    required this.templateId,
    this.template,
  });

  final String templateId;

  /// Passed via navigation `extra` from the carousel to avoid a refetch. Null
  /// when opened via a deep link, in which case we load it by id.
  final PlanTemplate? template;

  @override
  ConsumerState<PlanTemplateDetailScreen> createState() =>
      _PlanTemplateDetailScreenState();
}

class _PlanTemplateDetailScreenState
    extends ConsumerState<PlanTemplateDetailScreen> {
  bool _adopting = false;

  Future<void> _adopt(PlanTemplate template) async {
    setState(() => _adopting = true);
    try {
      final trip =
          await ref.read(planAdoptionServiceProvider).adoptTemplate(template);
      if (!mounted) return;
      context.go('/trip/${trip.id}');
    } catch (_) {
      if (!mounted) return;
      setState(() => _adopting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not start this plan. Please try again.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final passed = widget.template;
    if (passed != null) return _buildLoaded(context, passed);

    final async = ref.watch(planTemplateByIdProvider(widget.templateId));
    return async.when(
      loading: () => const BackToFallback(
        fallback: '/home',
        child: Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
      error: (_, __) => const BackToFallback(
        fallback: '/home',
        child: Scaffold(body: Center(child: Text('Could not load this plan.'))),
      ),
      data: (template) {
        if (template == null) {
          return const BackToFallback(
            fallback: '/home',
            child: Scaffold(body: Center(child: Text('Plan not found.'))),
          );
        }
        return _buildLoaded(context, template);
      },
    );
  }

  Widget _buildLoaded(BuildContext context, PlanTemplate template) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final itinerary = template.aiItinerary ?? const {};
    final timeline = (itinerary['timeline'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => e.map((k, v) => MapEntry(k.toString(), v)))
        .toList();
    final proTips = (itinerary['pro_tips'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();

    // Group timeline events by day for a clean day-by-day preview.
    final byDay = <int, List<Map<String, dynamic>>>{};
    for (final e in timeline) {
      final day = (e['day'] as num?)?.toInt() ?? 1;
      byDay.putIfAbsent(day, () => []).add(e);
    }
    final days = byDay.keys.toList()..sort();

    final currency = currencySymbol(template.currency);
    final totalCost = (itinerary['total_cost_estimate'] as num?)?.round();

    return BackToFallback(
      fallback: '/home',
      child: Scaffold(
        body: CustomScrollView(
          slivers: [
            _buildHeader(context, template),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              sliver: SliverToBoxAdapter(
                child: _StatRow(
                  items: [
                    if (template.durationDays != null)
                      (
                        Icons.event_rounded,
                        '${template.durationDays} ${template.durationDays == 1 ? 'day' : 'days'}',
                        'Duration'
                      ),
                    if (template.distanceKm != null)
                      (
                        Icons.straighten_rounded,
                        '${template.distanceKm!.round()} km',
                        'Distance'
                      ),
                    if (totalCost != null)
                      (
                        Icons.account_balance_wallet_rounded,
                        '$currency$totalCost',
                        'Est. cost'
                      ),
                  ],
                ),
              ),
            ),
            if (template.summary != null)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    template.summary!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                ),
              ),
            // Day-by-day timeline
            for (final day in days) ...[
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
                sliver: SliverToBoxAdapter(
                  child: Text(
                    days.length > 1 ? 'Day $day' : 'Itinerary',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverList.builder(
                  itemCount: byDay[day]!.length,
                  itemBuilder: (context, i) =>
                      _TimelineTile(event: byDay[day]![i]),
                ),
              ),
            ],
            // Pro tips
            if (proTips.isNotEmpty)
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 24, 20, 0),
                sliver: SliverToBoxAdapter(
                  child: _ProTips(tips: proTips),
                ),
              ),
            SliverToBoxAdapter(
              child: SizedBox(height: MediaQuery.of(context).padding.bottom + 100),
            ),
          ],
        ),
        bottomNavigationBar: _buildCta(context, template),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, PlanTemplate template) {
    final theme = Theme.of(context);
    final topPad = MediaQuery.of(context).padding.top;
    return SliverToBoxAdapter(
      child: Stack(
        children: [
          SizedBox(
            height: 240,
            width: double.infinity,
            child: template.coverImageUrl != null
                ? CachedNetworkImage(
                    imageUrl: template.coverImageUrl!,
                    fit: BoxFit.cover,
                    errorWidget: (_, __, ___) =>
                        Container(color: AppTheme.darkGreen),
                  )
                : Container(color: AppTheme.darkGreen),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.25),
                    Colors.black.withValues(alpha: 0.65),
                  ],
                ),
              ),
            ),
          ),
          // Back button
          Positioned(
            top: topPad + 8,
            left: 8,
            child: Material(
              color: Colors.black.withValues(alpha: 0.35),
              shape: const CircleBorder(),
              child: IconButton(
                icon: const Icon(Icons.arrow_back_rounded, color: Colors.white),
                onPressed: () => popOrGo(context, '/home'),
              ),
            ),
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 18,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  template.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Icon(Icons.place_rounded,
                        size: 14, color: Colors.white70),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '${template.startLocationName}  →  ${template.endLocationName}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: Colors.white70),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCta(BuildContext context, PlanTemplate template) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
        child: SizedBox(
          height: 54,
          child: FilledButton.icon(
            onPressed: _adopting ? null : () => _adopt(template),
            style: FilledButton.styleFrom(
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
            ),
            icon: _adopting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.white),
                  )
                : const Icon(Icons.add_road_rounded),
            label: Text(
              _adopting ? 'Setting up your trip…' : 'Use this plan',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
          ),
        ),
      ),
    );
  }
}

class _StatRow extends StatelessWidget {
  const _StatRow({required this.items});
  final List<(IconData, String, String)> items;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    return Row(
      children: [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(items[i].$1, size: 20, color: colorScheme.primary),
                  const SizedBox(height: 8),
                  Text(
                    items[i].$2,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w800),
                  ),
                  Text(
                    items[i].$3,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _TimelineTile extends StatelessWidget {
  const _TimelineTile({required this.event});
  final Map<String, dynamic> event;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final title = event['title']?.toString() ?? '';
    final subtitle = event['subtitle']?.toString();
    final time = event['time']?.toString();
    final isGem = event['is_hidden_gem'] == true;

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 48,
            child: Text(
              time ?? '',
              style: theme.textTheme.labelSmall?.copyWith(
                color: colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2, right: 12),
            child: Icon(
              isGem ? Icons.auto_awesome_rounded : Icons.circle,
              size: isGem ? 14 : 9,
              color: isGem ? AppTheme.terracotta : colorScheme.primary,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                if (subtitle != null && subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: colorScheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProTips extends StatelessWidget {
  const _ProTips({required this.tips});
  final List<String> tips;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.lightbulb_rounded,
                  size: 18, color: AppTheme.terracotta),
              const SizedBox(width: 8),
              Text('Pro tips',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w800)),
            ],
          ),
          const SizedBox(height: 10),
          for (final tip in tips)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('•  ',
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: colorScheme.onSurfaceVariant)),
                  Expanded(
                    child: Text(tip,
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(height: 1.35)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
