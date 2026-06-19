import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:travelino/features/plans/presentation/providers/plan_teaser_providers.dart';
import 'package:travelino/features/plans/presentation/widgets/plan_teaser_card.dart';

/// Home-screen "Ideas from {City}" row — cheap, on-demand AI trip ideas for
/// destinations reachable from the user's current city.
/// Now styled as a horizontal scroll of tall "story-like" portrait cards.
class PlanTeaserCarousel extends ConsumerWidget {
  const PlanTeaserCarousel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final teasersAsync = ref.watch(dynamicTeasersProvider);
    final city = ref.watch(currentCityProvider).valueOrNull;

    return teasersAsync.when(
      loading: () => const _Loading(),
      error: (_, __) => const SizedBox.shrink(),
      data: (teasers) {
        if (teasers.isEmpty) return const SizedBox.shrink();
        final cityName = city?.name ?? '';
        return Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  cityName.isNotEmpty ? 'Ideas from $cityName' : 'Trip ideas',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFamily: 'Georgia',
                    fontStyle: FontStyle.italic,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.5,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                child: Row(
                  children: [
                    Icon(Icons.auto_awesome_rounded,
                        size: 13, color: theme.colorScheme.primary),
                    const SizedBox(width: 5),
                    Text(
                      'Instantly crafted, tap to build',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(
                height: 220, // Increased height for the portrait "story" look
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  itemCount: teasers.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 12),
                  itemBuilder: (context, index) =>
                      PlanTeaserCard(teaser: teasers[index]),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Loading extends StatelessWidget {
  const _Loading();

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Container(
              width: 160,
              height: 18,
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(6),
              ),
            ),
          ),
          SizedBox(
            height: 220, // Match the new portrait height
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: 4, // Show more loading blocks since they are narrower
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (_, __) => Container(
                width: 140, // Match the new width
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
