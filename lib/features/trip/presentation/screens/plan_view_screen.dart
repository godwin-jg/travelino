import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/features/ai/data/plan_application_service.dart';
import 'package:travelino/features/ai/presentation/providers/ai_providers.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/shared/models/trip.dart';

class PlanViewScreen extends ConsumerStatefulWidget {
  const PlanViewScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<PlanViewScreen> createState() => _PlanViewScreenState();
}

class _PlanViewScreenState extends ConsumerState<PlanViewScreen> {
  bool _isApplying = false;

  Future<void> _applyPlan(Trip trip) async {
    final itinerary = trip.aiItinerary;
    if (itinerary == null) return;

    setState(() => _isApplying = true);

    try {
      final result = await ref.read(planApplicationServiceProvider).applyItinerary(
            trip: trip,
            itinerary: itinerary,
          );
      ref.invalidate(tripStopsProvider(widget.tripId));
      ref.invalidate(tripPlanningProvider(widget.tripId));
      ref.invalidate(recentTripsProvider);

      if (mounted) {
        final message = result.alreadySaved
            ? 'Route already saved and ready to open on the map.'
            : 'Route saved and optimized.';
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to apply plan: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isApplying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final stopsAsync = ref.watch(tripStopsProvider(widget.tripId));
    final replanState = ref.watch(replanProvider(widget.tripId));
    final userPos = ref.watch(userLocationProvider);
    final allStops = stopsAsync.valueOrNull ?? const [];
    final hasSelectedStops = allStops.any((stop) => stop.isSelected);

    ref.listen(replanProvider(widget.tripId), (_, next) {
      if (!context.mounted) return;
      if (next.completed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Plan updated from your current position'),
          ),
        );
        ref.read(replanProvider(widget.tripId).notifier).reset();
      } else if (next.hasError) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Replan failed: ${next.error}')),
        );
        ref.read(replanProvider(widget.tripId).notifier).reset();
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Your Route Plan'),
        actions: [
          if (hasSelectedStops)
            IconButton(
              onPressed: () => context.push('/trip/${widget.tripId}/map'),
              icon: const Icon(Icons.map_outlined),
              tooltip: 'Open map',
            ),
        ],
      ),
      body: tripAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
        data: (trip) {
          if (trip == null) {
            return const Center(child: Text('Trip not found'));
          }

          final itinerary = trip.aiItinerary;
          if (itinerary == null) {
            return _EmptyState(tripId: widget.tripId);
          }

          final timeline = itinerary['timeline'] as List<dynamic>? ?? [];
          final summary = itinerary['route_summary'] as String?;
          final totalDist = itinerary['total_distance_km'] as num?;
          final totalTripHrs = itinerary['total_trip_hours'] as num?;
          final totalCost = itinerary['total_cost_estimate'] as num?;
          final isPlanSaved = ref.read(planApplicationServiceProvider).isItineraryApplied(
                itinerary: itinerary,
                stops: allStops,
              );

          // Fallback for old-format plans
          final legacyStops = itinerary['stops'] as List<dynamic>? ?? [];
          if (timeline.isEmpty && legacyStops.isEmpty) {
            return _EmptyState(tripId: widget.tripId);
          }

          return Column(
            children: [
              // Stats header
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Row(
                  children: [
                    if (totalDist != null)
                      Expanded(
                        child: _StatPill(
                          icon: Icons.straighten_rounded,
                          value: '${totalDist.toStringAsFixed(0)} km',
                          label: 'Distance',
                          color: colorScheme.primaryContainer,
                          onColor: colorScheme.onPrimaryContainer,
                        ),
                      ),
                    if (totalDist != null) const SizedBox(width: 8),
                    if (totalTripHrs != null)
                      Expanded(
                        child: _StatPill(
                          icon: Icons.schedule_rounded,
                          value: '${totalTripHrs.toStringAsFixed(1)}h',
                          label: 'Duration',
                          color: colorScheme.secondaryContainer,
                          onColor: colorScheme.onSecondaryContainer,
                        ),
                      ),
                    if (totalTripHrs != null && totalCost != null) const SizedBox(width: 8),
                    if (totalCost != null)
                      Expanded(
                        child: _StatPill(
                          icon: Icons.account_balance_wallet_rounded,
                          value: '₹${totalCost.toStringAsFixed(0)}',
                          label: 'Est. Cost',
                          color: colorScheme.tertiaryContainer,
                          onColor: colorScheme.onTertiaryContainer,
                        ),
                      ),
                  ],
                ),
              ),

              if (summary != null && summary.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer.withAlpha(40),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: colorScheme.primary.withAlpha(40)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.auto_awesome, size: 16, color: colorScheme.primary),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            summary,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

              // Timeline list — grouped by day
              Expanded(
                child: timeline.isNotEmpty
                    ? _DayGroupedTimeline(
                        timeline: timeline.cast<Map<String, dynamic>>(),
                        recommendedDays: itinerary['recommended_days'] as int? ?? 1,
                        footer: _BottomActions(
                          isApplying: _isApplying,
                          isPlanSaved: isPlanSaved,
                          canReplan: isPlanSaved && userPos != null,
                          isReplanning: replanState.isLoading,
                          isSticky: false,
                          onOpenMap: () => context.push('/trip/${widget.tripId}/map'),
                          onApply: () => _applyPlan(trip),
                          onRegenerate: () {
                            final stopsAsync = ref.read(tripStopsProvider(widget.tripId));
                            final stops = stopsAsync.valueOrNull ?? [];
                            final vehiclesAsync = ref.read(vehiclesProvider);
                            Vehicle? vehicle;
                            if (trip.vehicleId != null) {
                              vehicle = vehiclesAsync.whenOrNull(
                                data: (vehicles) {
                                  try {
                                    return vehicles.firstWhere((v) => v.id == trip.vehicleId);
                                  } catch (_) {
                                    return null;
                                  }
                                },
                              );
                            }
                            context.push(
                              '/trip/${widget.tripId}/discover',
                              extra: {
                                'trip': trip,
                                'stops': stops,
                                'vehicle': vehicle,
                              },
                            );
                          },
                          onReplanFromHere: () {
                            final selected = allStops.where((s) => s.isSelected).toList();
                            if (userPos == null || selected.isEmpty) return;
                            final vehicle = ref
                                    .read(vehiclesProvider)
                                    .valueOrNull
                                    ?.isNotEmpty ==
                                true
                                ? ref.read(vehiclesProvider).value!.first
                                : null;
                            ref.read(replanProvider(widget.tripId).notifier).replan(
                                  trip: trip,
                                  remainingStops: selected,
                                  currentPos: userPos,
                                  vehicle: vehicle,
                                );
                          },
                        ),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
                        itemCount: legacyStops.length + 1,
                        itemBuilder: (context, index) {
                          if (index == legacyStops.length) {
                            return Padding(
                              padding: const EdgeInsets.only(top: 16),
                              child: _BottomActions(
                                isApplying: _isApplying,
                                isPlanSaved: isPlanSaved,
                                canReplan: isPlanSaved && userPos != null,
                                isReplanning: replanState.isLoading,
                                isSticky: false,
                                onOpenMap: () => context.push('/trip/${widget.tripId}/map'),
                                onApply: () => _applyPlan(trip),
                                onRegenerate: () {
                                  final stopsAsync = ref.read(tripStopsProvider(widget.tripId));
                                  final stops = stopsAsync.valueOrNull ?? [];
                                  final vehiclesAsync = ref.read(vehiclesProvider);
                                  Vehicle? vehicle;
                                  if (trip.vehicleId != null) {
                                    vehicle = vehiclesAsync.whenOrNull(
                                      data: (vehicles) {
                                        try {
                                          return vehicles.firstWhere((v) => v.id == trip.vehicleId);
                                        } catch (_) {
                                          return null;
                                        }
                                      },
                                    );
                                  }
                                  context.push(
                                    '/trip/${widget.tripId}/discover',
                                    extra: {
                                      'trip': trip,
                                      'stops': stops,
                                      'vehicle': vehicle,
                                    },
                                  );
                                },
                                onReplanFromHere: () {
                                  final selected = allStops.where((s) => s.isSelected).toList();
                                  if (userPos == null || selected.isEmpty) return;
                                  final vehicle = ref
                                          .read(vehiclesProvider)
                                          .valueOrNull
                                          ?.isNotEmpty ==
                                      true
                                      ? ref.read(vehiclesProvider).value!.first
                                      : null;
                                  ref.read(replanProvider(widget.tripId).notifier).replan(
                                        trip: trip,
                                        remainingStops: selected,
                                        currentPos: userPos,
                                        vehicle: vehicle,
                                      );
                                },
                              ),
                            );
                          }
                          final stop = legacyStops[index] as Map<String, dynamic>;
                          return _LegacyTimelineItem(
                            stop: stop,
                            index: index,
                            isLast: index == legacyStops.length - 1,
                          );
                        },
                      ),
              ),

            ],
          );
        },
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  const _StatPill({
    required this.icon,
    required this.value,
    required this.label,
    required this.color,
    required this.onColor,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color color;
  final Color onColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: onColor.withAlpha(180), size: 18),
          const SizedBox(height: 6),
          Text(
            value,
            style: theme.textTheme.titleSmall?.copyWith(
              color: onColor,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            style: theme.textTheme.bodySmall?.copyWith(
              color: onColor.withAlpha(160),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

class _LegacyTimelineItem extends StatelessWidget {
  const _LegacyTimelineItem({
    required this.stop,
    required this.index,
    required this.isLast,
  });

  final Map<String, dynamic> stop;
  final int index;
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    final name = stop['name'] as String? ?? 'Stop ${index + 1}';
    final duration = stop['duration_minutes'] as int?;
    final fee = (stop['entry_fee'] as num?)?.toDouble() ?? 0;
    final time = stop['time'] as String?;
    final notes = stop['notes'] as String?;
    final category = stop['category'] as String?;

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 32,
            child: Column(
              children: [
                Container(
                  width: 14,
                  height: 14,
                  decoration: BoxDecoration(
                    color: colorScheme.secondary,
                    shape: BoxShape.circle,
                    border: Border.all(
                        color: colorScheme.surface, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: colorScheme.secondary.withAlpha(40),
                        blurRadius: 6,
                        spreadRadius: 1,
                      ),
                    ],
                  ),
                ),
                if (!isLast)
                  Expanded(
                    child: Container(
                      width: 2,
                      color: colorScheme.outlineVariant,
                    ),
                  ),
              ],
            ),
          ),
          Expanded(
              child: Padding(
                  padding: EdgeInsets.only(bottom: isLast ? 0 : 20),
                  child: Card(
                    margin: EdgeInsets.zero,
                    elevation: 0,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (time != null) ...[
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: colorScheme.primary,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                time,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: colorScheme.onPrimary,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                          Expanded(
                            child: Text(
                              name,
                              style: theme.textTheme.titleSmall,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (category != null) ...[
                            Icon(Icons.category_outlined,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text(
                              category,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (duration != null) ...[
                            Icon(Icons.schedule,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 4),
                            Text(
                              '${duration}m',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          if (fee > 0) ...[
                            Icon(Icons.currency_rupee,
                                size: 14,
                                color: colorScheme.onSurfaceVariant),
                            const SizedBox(width: 2),
                            Text(
                              fee.toStringAsFixed(0),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (notes != null && notes.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(
                          notes,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EmptyState extends ConsumerWidget {
  const _EmptyState({required this.tripId});

  final String tripId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.auto_awesome,
              size: 64,
              color: colorScheme.primary.withAlpha(120),
            ),
            const SizedBox(height: 16),
            Text(
              'No Plan Yet',
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'Generate an AI-powered travel plan for your trip with optimized stops and timing.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: () => _navigateToGenerator(context, ref),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Generate Plan'),
            ),
          ],
        ),
      ),
    );
  }

  void _navigateToGenerator(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.read(tripDetailProvider(tripId));
    final trip = tripAsync.valueOrNull;
    if (trip == null) return;

    final stopsAsync = ref.read(tripStopsProvider(tripId));
    final stops = stopsAsync.valueOrNull ?? [];

    final vehiclesAsync = ref.read(vehiclesProvider);
    Vehicle? vehicle;
    if (trip.vehicleId != null) {
      vehicle = vehiclesAsync.whenOrNull(
        data: (vehicles) {
          try {
            return vehicles.firstWhere((v) => v.id == trip.vehicleId);
          } catch (_) {
            return null;
          }
        },
      );
    }

    context.push(
      '/trip/$tripId/discover',
      extra: {
        'trip': trip,
        'stops': stops,
        'vehicle': vehicle,
      },
    );
  }
}

class _BottomActions extends StatelessWidget {
  const _BottomActions({
    required this.isApplying,
    required this.isPlanSaved,
    required this.canReplan,
    required this.isReplanning,
    this.isSticky = true,
    required this.onApply,
    required this.onOpenMap,
    required this.onRegenerate,
    required this.onReplanFromHere,
  });

  final bool isApplying;
  final bool isPlanSaved;
  final bool canReplan;
  final bool isReplanning;
  final bool isSticky;
  final VoidCallback onApply;
  final VoidCallback onOpenMap;
  final VoidCallback onRegenerate;
  final VoidCallback onReplanFromHere;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        isSticky ? MediaQuery.of(context).padding.bottom + 12 : 12,
      ),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: isSticky
            ? Border(
                top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
              )
            : Border.all(color: colorScheme.outlineVariant.withAlpha(60)),
        borderRadius: isSticky ? null : BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: isApplying || isReplanning
                  ? null
                  : (canReplan ? onReplanFromHere : onRegenerate),
              icon: isReplanning
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(canReplan ? Icons.my_location_rounded : Icons.refresh),
              label: Text(canReplan ? 'Replan From Here' : 'Regenerate'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed: isApplying
                  ? null
                  : (isPlanSaved ? onOpenMap : onApply),
              icon: isApplying
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(isPlanSaved
                      ? Icons.map_rounded
                      : Icons.check),
              label: Text(isApplying
                  ? 'Applying...'
                  : (isPlanSaved ? 'Open Map' : 'Save Route')),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Day-grouped timeline — sticky day headers + per-day event lists
// ---------------------------------------------------------------------------

class _DayEvent {
  const _DayEvent({required this.event, required this.globalIndex});
  final Map<String, dynamic> event;
  final int globalIndex;
}

class _DayGroupedTimeline extends StatelessWidget {
  const _DayGroupedTimeline({
    required this.timeline,
    required this.recommendedDays,
    required this.footer,
  });

  final List<Map<String, dynamic>> timeline;
  final int recommendedDays;
  final Widget footer;

  @override
  Widget build(BuildContext context) {
    // Group events by day, preserving insertion order.
    final grouped = <int, List<_DayEvent>>{};
    for (var i = 0; i < timeline.length; i++) {
      final event = timeline[i];
      final day = event['day'] as int? ?? 1;
      grouped.putIfAbsent(day, () => []).add(_DayEvent(event: event, globalIndex: i));
    }

    final days = grouped.keys.toList()..sort();
    final totalEvents = timeline.length;
    final multiDay = recommendedDays > 1 && days.length > 1;

    final slivers = <Widget>[
      const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
    ];

    for (final day in days) {
      final events = grouped[day]!;

      if (multiDay) {
        slivers.add(SliverPersistentHeader(
          pinned: true,
          delegate: _DayHeaderDelegate(day: day),
        ));
      }

      slivers.add(SliverList(
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final item = events[index];
            final globalIdx = item.globalIndex;
            final event = item.event;
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: PlanTimelineCard(
                time: event['time'] as String? ?? '',
                endTime: event['end_time'] as String?,
                title: event['title'] as String? ?? '',
                subtitle: event['subtitle'] as String?,
                type: event['type'] as String? ?? '',
                durationMinutes: event['duration_minutes'] as num?,
                distanceKm: event['distance_km'] as num?,
                costEstimate: event['cost_estimate'] as num?,
                roadInfo: event['road_info'] as String?,
                tip: event['tip'] as String?,
                isHiddenGem: event['is_hidden_gem'] as bool? ?? false,
                isFirst: globalIdx == 0,
                isLast: globalIdx == totalEvents - 1,
                day: day,
                isFirstInDay: false, // sticky header handles day label
              ),
            );
          },
          childCount: events.length,
        ),
      ));
    }

    slivers.add(
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.xl,
          ),
          child: footer,
        ),
      ),
    );

    return CustomScrollView(slivers: slivers);
  }
}

class _DayHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _DayHeaderDelegate({required this.day});
  final int day;

  static const _height = 56.0;

  @override
  double get minExtent => _height;

  @override
  double get maxExtent => _height;

  @override
  bool shouldRebuild(_DayHeaderDelegate oldDelegate) => oldDelegate.day != day;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return ColoredBox(
      color: theme.scaffoldBackgroundColor,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.xs,
          AppSpacing.lg,
          AppSpacing.sm,
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.xs + 1,
              ),
              decoration: BoxDecoration(
                color: cs.primary.withValues(alpha: 0.12),
                borderRadius: AppRadii.brPill,
                border: Border.all(color: cs.primary.withValues(alpha: 0.2)),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.calendar_today_rounded, size: 14, color: cs.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    'Day $day',
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: cs.primary,
                      letterSpacing: -0.2,
                      height: 1.0,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(child: Container(height: 1, color: cs.outlineVariant)),
          ],
        ),
      ),
    );
  }
}
