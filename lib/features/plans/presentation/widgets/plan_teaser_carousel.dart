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

    if (teasersAsync.isLoading) return _Loading(cityName: city?.name);
    if (teasersAsync.hasError) return const SizedBox.shrink();
    
    final teasers = teasersAsync.valueOrNull;
    if (teasers == null || teasers.isEmpty) return const SizedBox.shrink();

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
            height: kPlanTeaserCardHeight,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20),
              itemCount: teasers.length + 1,
              separatorBuilder: (_, __) => const SizedBox(width: 12),
              itemBuilder: (context, index) {
                if (index == teasers.length) {
                  return _ShuffleCard(
                    onShuffle: () => ref
                        .read(dynamicTeasersProvider.notifier)
                        .fetchMore(),
                  );
                }
                return PlanTeaserCard(teaser: teasers[index]);
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _Loading extends StatefulWidget {
  const _Loading({this.cityName});
  final String? cityName;

  @override
  State<_Loading> createState() => _LoadingState();
}

class _LoadingState extends State<_Loading> with SingleTickerProviderStateMixin {
  late final _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final loadingText = widget.cityName != null && widget.cityName!.isNotEmpty
        ? '✨ Picking ideas for you in ${widget.cityName}...'
        : '✨ Picking ideas for you...';

    return FadeTransition(
      opacity: Tween<double>(begin: 0.4, end: 1.0).animate(CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut)),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
              child: Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      loadingText,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: kPlanTeaserCardHeight,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 20),
                itemCount: 4,
                separatorBuilder: (_, __) => const SizedBox(width: 12),
                itemBuilder: (_, __) => Container(
                  width: kPlanTeaserCardWidth,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.surfaceContainerHighest.withAlpha(150),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Container(
                          decoration: BoxDecoration(
                            color: colorScheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      Container(
                        width: double.infinity,
                        height: 14,
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                      const SizedBox(height: 8),
                      Container(
                        width: 80,
                        height: 12,
                        decoration: BoxDecoration(
                          color: colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ShuffleCard extends StatefulWidget {
  const _ShuffleCard({required this.onShuffle});

  /// Returns `true` when fresh ideas were added, `false` when none came back.
  final Future<bool> Function() onShuffle;

  @override
  State<_ShuffleCard> createState() => _ShuffleCardState();
}

class _ShuffleCardState extends State<_ShuffleCard> {
  bool _isLoading = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: _isLoading
          ? null
          : () async {
              // Captured before the await so we never touch context across the
              // async gap.
              final messenger = ScaffoldMessenger.of(context);
              setState(() => _isLoading = true);
              var added = false;
              try {
                added = await widget.onShuffle();
              } finally {
                if (mounted) {
                  setState(() => _isLoading = false);
                }
              }
              if (mounted && !added) {
                messenger.showSnackBar(
                  const SnackBar(
                    content: Text('No more ideas right now — try again later'),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            },
      child: Container(
        width: kPlanTeaserCardWidth,
        decoration: BoxDecoration(
          color: colorScheme.surfaceContainerHighest.withAlpha(50),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: colorScheme.outlineVariant.withAlpha(100)),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: colorScheme.primary.withAlpha(20),
                shape: BoxShape.circle,
              ),
              child: _isLoading
                  ? SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: colorScheme.primary,
                      ),
                    )
                  : Icon(Icons.add_rounded, color: colorScheme.primary),
            ),
            const SizedBox(height: 12),
            Text(
              _isLoading ? 'Loading...' : 'More Ideas',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: colorScheme.primary,
                  ),
            ),
          ],
        ),
      ),
    );
  }
}
