import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/shared/models/stop.dart';

class RouteSummaryCard extends ConsumerWidget {
  const RouteSummaryCard({
    super.key,
    required this.routes,
    required this.selectedStops,
    this.primaryAction,
  });

  final List<RouteInfo> routes;
  final List<Stop> selectedStops;
  final Widget? primaryAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedIndex = ref.watch(selectedRouteIndexProvider);

    if (routes.isEmpty) return const SizedBox.shrink();

    final currentRoute =
        selectedIndex < routes.length ? routes[selectedIndex] : routes.first;
    final totalCost = selectedStops.fold<double>(
        0, (sum, stop) => sum + stop.entryFee);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.route_rounded,
                    size: 20, color: colorScheme.primary),
                const SizedBox(width: 8),
                Text(
                  'Route',
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                if (currentRoute.summary.isNotEmpty)
                  Flexible(
                    child: Text(
                      currentRoute.summary,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _InfoChip(
                  icon: Icons.straighten,
                  label: currentRoute.distance,
                  color: colorScheme.primary,
                ),
                _InfoChip(
                  icon: Icons.timer_outlined,
                  label: currentRoute.duration,
                  color: colorScheme.tertiary,
                ),
                _InfoChip(
                  icon: Icons.place_outlined,
                  label: '${selectedStops.length} stops',
                  color: colorScheme.secondary,
                ),
                _InfoChip(
                  icon: Icons.currency_rupee,
                  label: totalCost.toStringAsFixed(0),
                  color: Colors.orange.shade700,
                ),
              ],
            ),
            if (routes.length > 1) ...[
              const SizedBox(height: 12),
              SizedBox(
                height: 36,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: routes.length,
                  separatorBuilder: (context, index) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final isActive = index == selectedIndex;
                    final routeColors = [
                      colorScheme.primary,
                      colorScheme.secondary,
                      colorScheme.tertiary,
                    ];
                    final color = routeColors[index % routeColors.length];

                    return ChoiceChip(
                      label: Text(
                        'Route ${index + 1}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: isActive
                              ? Colors.white
                              : colorScheme.onSurfaceVariant,
                          fontWeight: isActive ? FontWeight.bold : FontWeight.normal,
                        ),
                      ),
                      selected: isActive,
                      selectedColor: color,
                      backgroundColor: colorScheme.surfaceContainerHighest.withAlpha(150),
                      side: BorderSide.none,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) {
                        ref.read(selectedRouteIndexProvider.notifier).state =
                            index;
                      },
                    );
                  },
                ),
              ),
            ],
            if (primaryAction != null) ...[
              const SizedBox(height: 16),
              primaryAction!,
            ],
          ],
        ),
      ),
    );
  }
}

class _InfoChip extends StatelessWidget {
  const _InfoChip({
    required this.icon,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ],
      ),
    );
  }
}
