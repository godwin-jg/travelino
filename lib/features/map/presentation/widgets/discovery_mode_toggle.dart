import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/map/data/hidden_gem_service.dart';
import 'package:travelino/features/map/presentation/providers/discovery_providers.dart';

class DiscoveryModeToggle extends ConsumerWidget {
  const DiscoveryModeToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final mode = ref.watch(discoveryModeProvider);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: SegmentedButton<DiscoveryMode>(
        segments: [
        ButtonSegment<DiscoveryMode>(
          value: DiscoveryMode.tourist,
          icon: const Icon(Icons.groups, size: 18),
          label: const Text('Tourist'),
          tooltip: 'Popular spots with 500+ reviews',
        ),
        ButtonSegment<DiscoveryMode>(
          value: DiscoveryMode.local,
          icon: const Icon(Icons.diamond, size: 18),
          label: const Text('Hidden Gems'),
          tooltip: 'High-rated undiscovered places (<200 reviews)',
        ),
        ButtonSegment<DiscoveryMode>(
          value: DiscoveryMode.all,
          icon: const Icon(Icons.explore, size: 18),
          label: const Text('All'),
          tooltip: 'Show all nearby places',
        ),
      ],
      selected: {mode},
      onSelectionChanged: (Set<DiscoveryMode> selected) {
        ref.read(discoveryModeProvider.notifier).state = selected.first;
      },
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        ),
      ),
      showSelectedIcon: true,
    ),
    );
  }
}
