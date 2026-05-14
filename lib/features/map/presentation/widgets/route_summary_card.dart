import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/theme/app_theme.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/map/data/directions_service.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/shared/models/stop.dart';

class RouteSummaryCard extends ConsumerStatefulWidget {
  const RouteSummaryCard({
    super.key,
    required this.routes,
    required this.selectedStops,
    this.primaryAction,
    this.currencyCode = 'INR',
    this.profileCurrencyCode = 'INR',
  });

  final List<RouteInfo> routes;
  final List<Stop> selectedStops;
  final Widget? primaryAction;
  final String currencyCode;
  final String profileCurrencyCode;

  @override
  ConsumerState<RouteSummaryCard> createState() => _RouteSummaryCardState();
}

class _RouteSummaryCardState extends ConsumerState<RouteSummaryCard> {
  final _sheetController = DraggableScrollableController();

  @override
  void dispose() {
    _sheetController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selectedIndex = ref.watch(selectedRouteIndexProvider);

    if (widget.routes.isEmpty) return const SizedBox.shrink();

    final currentRoute = selectedIndex < widget.routes.length
        ? widget.routes[selectedIndex]
        : widget.routes.first;

    final totalCost = widget.selectedStops
        .fold<double>(0, (sum, stop) => sum + stop.entryFee);

    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: 0.35,
      minChildSize: 0.15,
      maxChildSize: 0.85,
      snap: true,
      snapSizes: const [0.15, 0.35, 0.85],
      builder: (context, scrollController) {
        return ClipRRect(
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
            child: Container(
              decoration: BoxDecoration(
                color: colorScheme.surface.withAlpha(230),
                borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withAlpha(20),
                    blurRadius: 16,
                    offset: const Offset(0, -6),
                  ),
                ],
              ),
              child: CustomScrollView(
                controller: scrollController,
                slivers: [
                  // Drag handle
                  SliverToBoxAdapter(
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 8),
                        child: Container(
                          width: 40,
                          height: 4,
                          decoration: BoxDecoration(
                            color: colorScheme.onSurfaceVariant.withAlpha(100),
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ),
                  ),

                  // Header Info
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(Icons.directions_car_rounded,
                                  size: 22, color: colorScheme.primary),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  currentRoute.summary.isNotEmpty
                                      ? currentRoute.summary
                                      : 'Optimized Route',
                                  style: theme.textTheme.titleMedium?.copyWith(
                                    fontWeight: FontWeight.bold,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              if (totalCost > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 4),
                                  decoration: BoxDecoration(
                                    color: Colors.orange.shade700.withAlpha(20),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: Colors.orange.shade700.withAlpha(50),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(Icons.account_balance_wallet_outlined,
                                          size: 14, color: Colors.orange.shade800),
                                      const SizedBox(width: 2),
                                      Text(
                                        formatPrice(totalCost, currencyCode: widget.currencyCode, profileCurrencyCode: widget.profileCurrencyCode),
                                        style: theme.textTheme.labelMedium?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: Colors.orange.shade800,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _InfoChip(
                                icon: Icons.straighten_rounded,
                                label: currentRoute.distance,
                                color: colorScheme.primary,
                              ),
                              _InfoChip(
                                icon: Icons.schedule_rounded,
                                label: currentRoute.duration,
                                color: AppTheme.darkGreen,
                              ),
                              _InfoChip(
                                icon: Icons.place_rounded,
                                label: '${widget.selectedStops.length} stops',
                                color: colorScheme.tertiary,
                              ),
                            ],
                          ),
                          if (widget.routes.length > 1) ...[
                            const SizedBox(height: 16),
                            SizedBox(
                              height: 38,
                              child: ListView.separated(
                                scrollDirection: Axis.horizontal,
                                itemCount: widget.routes.length,
                                separatorBuilder: (context, index) =>
                                    const SizedBox(width: 8),
                                itemBuilder: (context, index) {
                                  final isActive = index == selectedIndex;
                                  return ChoiceChip(
                                    label: Text(
                                      'Route ${index + 1}',
                                      style: theme.textTheme.labelMedium?.copyWith(
                                        color: isActive
                                            ? colorScheme.onPrimary
                                            : colorScheme.onSurfaceVariant,
                                        fontWeight: isActive
                                            ? FontWeight.w700
                                            : FontWeight.w500,
                                      ),
                                    ),
                                    selected: isActive,
                                    selectedColor: colorScheme.primary,
                                    showCheckmark: false,
                                    backgroundColor: colorScheme
                                        .surfaceContainerHighest
                                        .withAlpha(120),
                                    side: BorderSide.none,
                                    onSelected: (_) {
                                      ref
                                          .read(selectedRouteIndexProvider.notifier)
                                          .state = index;
                                    },
                                  );
                                },
                              ),
                            ),
                          ],
                          if (widget.primaryAction != null) ...[
                            const SizedBox(height: 16),
                            widget.primaryAction!,
                          ],
                          const SizedBox(height: 20),
                          Text(
                            'Itinerary',
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: colorScheme.onSurfaceVariant,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const SizedBox(height: 8),
                        ],
                      ),
                    ),
                  ),

                  // Interactive Timeline
                  SliverPadding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) {
                          final stop = widget.selectedStops[index];
                          final isLast = index == widget.selectedStops.length - 1;
                          final hasPrice = stop.entryFee > 0;

                          return IntrinsicHeight(
                            child: Row(
                              children: [
                                // Timeline Node
                                SizedBox(
                                  width: 40,
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 16,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: colorScheme.surface,
                                          border: Border.all(
                                            color: index == 0
                                                ? AppTheme.darkGreen
                                                : isLast
                                                    ? colorScheme.error
                                                    : colorScheme.primary,
                                            width: 4,
                                          ),
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      if (!isLast)
                                        Expanded(
                                          child: Container(
                                            width: 2,
                                            color: colorScheme.outlineVariant
                                                .withAlpha(80),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                // Content Card
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 16),
                                    child: Container(
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: colorScheme.surfaceContainerLowest,
                                        borderRadius: BorderRadius.circular(16),
                                        border: Border.all(
                                          color: colorScheme.outlineVariant
                                              .withAlpha(50),
                                        ),
                                        boxShadow: [
                                          BoxShadow(
                                            color: colorScheme.shadow.withAlpha(5),
                                            blurRadius: 8,
                                            offset: const Offset(0, 2),
                                          ),
                                        ],
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  stop.name,
                                                  style: theme.textTheme.titleSmall
                                                      ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  stop.category != null
                                                      ? stop.category![0].toUpperCase() +
                                                          stop.category!.substring(1)
                                                      : 'Place of interest',
                                                  style: theme.textTheme.bodySmall
                                                      ?.copyWith(
                                                    color: colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          if (hasPrice) ...[
                                            const SizedBox(width: 8),
                                            Container(
                                              padding: const EdgeInsets.symmetric(
                                                  horizontal: 8, vertical: 4),
                                              decoration: BoxDecoration(
                                                color: colorScheme.surface,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                                border: Border.all(
                                                  color: Colors.orange.shade700
                                                      .withAlpha(50),
                                                ),
                                              ),
                                              child: Text(
                                                formatPrice(stop.entryFee, currencyCode: widget.currencyCode, profileCurrencyCode: widget.profileCurrencyCode),
                                                style: theme.textTheme.labelMedium
                                                    ?.copyWith(
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.orange.shade800,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                        childCount: widget.selectedStops.length,
                      ),
                    ),
                  ),

                  // Bottom Padding
                  SliverToBoxAdapter(
                    child: SizedBox(
                        height: MediaQuery.of(context).padding.bottom + 20),
                  ),
                ],
              ),
            ),
          ),
        );
      },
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withAlpha(20),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withAlpha(30)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: color,
                  fontWeight: FontWeight.w700,
                ),
          ),
        ],
      ),
    );
  }
}
