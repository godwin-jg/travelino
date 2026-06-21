import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:travelino/features/plans/presentation/providers/plan_template_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_template_card.dart';

/// Home-screen section: curated plans ranked by proximity.
/// Now displays the top plan as a large featured card, and the rest as a compact list.
class PlanTemplateCarousel extends ConsumerWidget {
  const PlanTemplateCarousel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final templatesAsync = ref.watch(nearbyPlanTemplatesProvider);
    final location = ref.watch(userLocationProvider).valueOrNull;

    return templatesAsync.when(
      loading: () => const _LoadingFeed(),
      error: (_, __) => const SizedBox.shrink(),
      data: (templates) {
        if (templates.isEmpty) return const SizedBox.shrink();
        
        final featuredTemplate = templates.first;
        final remainingTemplates = templates.skip(1).take(3).toList(); // Show max 3 more

        return Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Trending near you',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.3,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => context.push('/plans/discover'),
                      child: const Text('See all'),
                    ),
                  ],
                ),
              ),
              // Featured Top Plan
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: PlanTemplateCard(
                  template: featuredTemplate,
                  distanceKm: featuredTemplate.distanceKmFrom(location?.lat, location?.lng),
                ),
              ),
              // Remaining Plans as Compact List
              if (remainingTemplates.isNotEmpty) ...[
                const SizedBox(height: 12),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  child: Column(
                    children: remainingTemplates.map((t) {
                      return CompactPlanTemplateTile(
                        template: t,
                        distanceKm: t.distanceKmFrom(location?.lat, location?.lng),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _LoadingFeed extends StatelessWidget {
  const _LoadingFeed();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24, left: 20, right: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 140,
            height: 18,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(height: 14),
          // Fake featured card
          Container(
            width: double.infinity,
            height: 200,
            decoration: BoxDecoration(
              color: colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(24),
            ),
          ),
          const SizedBox(height: 16),
          // Fake list tiles
          for (int i = 0; i < 2; i++) ...[
            Row(
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                const SizedBox(width: 16),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 180,
                      height: 14,
                      color: colorScheme.surfaceContainerHighest,
                    ),
                    const SizedBox(height: 8),
                    Container(
                      width: 100,
                      height: 12,
                      color: colorScheme.surfaceContainerHighest,
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ],
      ),
    );
  }
}
