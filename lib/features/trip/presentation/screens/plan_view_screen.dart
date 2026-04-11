import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import 'package:travelino/core/constants/app_constants.dart';
import 'package:travelino/core/ui/ui.dart';
import 'package:travelino/features/ai/presentation/widgets/plan_timeline_card.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/shared/models/stop.dart';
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
      final stopRepo = ref.read(stopRepositoryProvider);
      final now = DateTime.now();

      // New timeline format
      final timeline = itinerary['timeline'] as List<dynamic>? ?? [];
      if (timeline.isNotEmpty) {
        final stoppableTypes = {'attraction', 'viewpoint', 'hidden_gem', 'photo_op', 'hotel'};
        final stoppableEvents = timeline
            .cast<Map<String, dynamic>>()
            .where((e) => stoppableTypes.contains(e['type']))
            .toList();

        for (var i = 0; i < stoppableEvents.length; i++) {
          final s = stoppableEvents[i];
          final lat = (s['lat'] as num?)?.toDouble() ?? 0;
          final lng = (s['lng'] as num?)?.toDouble() ?? 0;
          if (lat == 0 && lng == 0) continue;

          final stop = Stop(
            id: const Uuid().v4(),
            tripId: widget.tripId,
            name: s['title'] as String? ?? 'Stop ${i + 1}',
            lat: lat,
            lng: lng,
            category: AppConstants.mapCategoryForDb(s['type'] as String?),
            entryFee: (s['cost_estimate'] as num?)?.toDouble() ?? 0,
            estimatedDurationMinutes: (s['duration_minutes'] as num?)?.toInt(),
            vibeTags: const [],
            isHiddenGem: s['is_hidden_gem'] as bool? ?? false,
            isSelected: true,
            orderIndex: i,
            photoUrls: [],
            createdAt: now,
            updatedAt: now,
          );
          await stopRepo.addStop(stop);
        }

        ref.invalidate(tripStopsProvider(widget.tripId));
        ref.invalidate(tripPlanningProvider(widget.tripId));

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('${stoppableEvents.length} stops added from plan')),
          );
          context.pop();
        }
        return;
      }

      // Legacy format fallback
      final stops = itinerary['stops'] as List<dynamic>? ?? [];
      for (var i = 0; i < stops.length; i++) {
        final s = stops[i] as Map<String, dynamic>;
        final stop = Stop(
          id: const Uuid().v4(),
          tripId: widget.tripId,
          placeId: s['place_id'] as String?,
          name: s['name'] as String? ?? 'Stop ${i + 1}',
          lat: (s['lat'] as num?)?.toDouble() ?? 0,
          lng: (s['lng'] as num?)?.toDouble() ?? 0,
          category: AppConstants.mapCategoryForDb(s['category'] as String?),
          entryFee: (s['entry_fee'] as num?)?.toDouble() ?? 0,
          estimatedDurationMinutes: (s['duration_minutes'] as num?)?.toInt(),
          vibeTags: (s['vibe_tags'] as List<dynamic>?)
                  ?.map((e) => e as String)
                  .toList() ??
              [],
          isHiddenGem: s['is_hidden_gem'] as bool? ?? false,
          isSelected: true,
          orderIndex: i,
          photoUrls: [],
          createdAt: now,
          updatedAt: now,
        );
        await stopRepo.addStop(stop);
      }

      ref.invalidate(tripStopsProvider(widget.tripId));
      ref.invalidate(tripPlanningProvider(widget.tripId));

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${stops.length} stops added from plan')),
        );
        context.pop();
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

    return Scaffold(
      appBar: AppBar(title: const Text('AI Itinerary')),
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
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 100),
                        itemCount: legacyStops.length,
                        itemBuilder: (context, index) {
                          final stop = legacyStops[index] as Map<String, dynamic>;
                          return _LegacyTimelineItem(
                            stop: stop,
                            index: index,
                            isLast: index == legacyStops.length - 1,
                          );
                        },
                      ),
              ),

              _BottomActions(
                isApplying: _isApplying,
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
              'No Itinerary Yet',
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
    required this.onApply,
    required this.onRegenerate,
  });

  final bool isApplying;
  final VoidCallback onApply;
  final VoidCallback onRegenerate;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: EdgeInsets.fromLTRB(
          20, 12, 20, MediaQuery.of(context).padding.bottom + 12),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: Border(
          top: BorderSide(color: colorScheme.outlineVariant.withAlpha(60)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: isApplying ? null : onRegenerate,
              icon: const Icon(Icons.refresh),
              label: const Text('Regenerate'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton.icon(
              onPressed: isApplying ? null : onApply,
              icon: isApplying
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.check),
              label: Text(isApplying ? 'Applying...' : 'Apply Plan'),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Day-grouped timeline — inserts prominent day dividers between groups
// ---------------------------------------------------------------------------

class _DayGroupedTimeline extends StatelessWidget {
  const _DayGroupedTimeline({
    required this.timeline,
    required this.recommendedDays,
  });

  final List<Map<String, dynamic>> timeline;
  final int recommendedDays;

  @override
  Widget build(BuildContext context) {
    // Build a mixed list: day dividers interleaved with event cards.
    // Each entry is tagged so the builder knows what to render.
    final items = <_TimelineItem>[];
    int? lastDay;

    for (var i = 0; i < timeline.length; i++) {
      final event = timeline[i];
      final day = event['day'] as int? ?? 1;
      final isNewDay = day != lastDay;

      if (isNewDay && recommendedDays > 1) {
        items.add(_TimelineItem.divider(day));
      }

      items.add(_TimelineItem.event(
        event: event,
        index: i,
        isFirst: i == 0,
        isLast: i == timeline.length - 1,
        isFirstInDay: isNewDay,
        day: day,
      ));

      lastDay = day;
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        100,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        if (item.isDivider) {
          return _DayDivider(day: item.day);
        }
        final event = item.event!;
        return PlanTimelineCard(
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
          isFirst: item.isFirst,
          isLast: item.isLast,
          day: item.day,
          isFirstInDay: item.isFirstInDay,
        );
      },
    );
  }
}

class _TimelineItem {
  const _TimelineItem.divider(this.day)
      : isDivider = true,
        event = null,
        isFirst = false,
        isLast = false,
        isFirstInDay = false;

  const _TimelineItem.event({
    required this.event,
    required int index,
    required this.isFirst,
    required this.isLast,
    required this.isFirstInDay,
    required this.day,
  }) : isDivider = false;

  final bool isDivider;
  final Map<String, dynamic>? event;
  final int day;
  final bool isFirst;
  final bool isLast;
  final bool isFirstInDay;
}

class _DayDivider extends StatelessWidget {
  const _DayDivider({required this.day});
  final int day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.lg,
        bottom: AppSpacing.md,
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: cs.primary.withValues(alpha: 0.12),
              borderRadius: AppRadii.brPill,
              border: Border.all(
                color: cs.primary.withValues(alpha: 0.2),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.calendar_today_rounded,
                  size: 14,
                  color: cs.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  'Day $day',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: cs.primary,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Container(
              height: 1,
              color: cs.outlineVariant,
            ),
          ),
        ],
      ),
    );
  }
}
