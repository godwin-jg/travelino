import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/features/trip/presentation/widgets/budget_tracker.dart';
import 'package:travelino/features/trip/presentation/widgets/fuel_estimator.dart';
import 'package:travelino/features/trip/presentation/widgets/stop_list_tile.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class TripDetailScreen extends ConsumerStatefulWidget {
  const TripDetailScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<TripDetailScreen> createState() => _TripDetailScreenState();
}

class _TripDetailScreenState extends ConsumerState<TripDetailScreen> {
  bool _didAutoRedirect = false;

  @override
  Widget build(BuildContext context) {
    final tripAsync = ref.watch(tripDetailProvider(widget.tripId));
    final planningState = ref.watch(tripPlanningProvider(widget.tripId));
    final vehiclesAsync = ref.watch(vehiclesProvider);

    return tripAsync.when(
      loading: () => Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.cloud_off_rounded,
                  size: 48,
                  color: Theme.of(context).colorScheme.onSurfaceVariant),
              const SizedBox(height: 12),
              const Text('Couldn\'t load trip'),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => ref.invalidate(tripDetailProvider(widget.tripId)),
                child: const Text('Try again'),
              ),
            ],
          ),
        ),
      ),
      data: (trip) {
        if (trip == null) {
          return Scaffold(
            appBar: AppBar(),
            body: const Center(child: Text('Trip not found')),
          );
        }

        final stops = planningState.stops;

        // Auto-redirect to discovery if draft with no stops
        if (!_didAutoRedirect &&
            trip.status == 'draft' &&
            stops.isEmpty &&
            planningState.hasLoaded) {
          _didAutoRedirect = true;
          final vehicle = vehiclesAsync.whenOrNull<Vehicle?>(
            data: (vehicles) {
              if (trip.vehicleId == null) return null;
              try {
                return vehicles.firstWhere((v) => v.id == trip.vehicleId);
              } catch (_) {
                return null;
              }
            },
          );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              context.push('/trip/${trip.id}/preferences', extra: {
                'trip': trip,
                'stops': stops,
                'vehicle': vehicle,
              });
            }
          });
        }

        final selectedStops =
            stops.where((s) => s.isSelected).toList()
              ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

        final vehicle = vehiclesAsync.whenOrNull<Vehicle?>(
          data: (vehicles) {
            if (trip.vehicleId == null) return null;
            try {
              return vehicles.firstWhere((v) => v.id == trip.vehicleId);
            } catch (_) {
              return null;
            }
          },
        );

        final fuelStopIndices = vehicle != null
            ? ref.watch(fuelStopsNeededProvider(
                (vehicle: vehicle, trip: trip, stops: stops)))
            : <int>[];

        final arrivalTimes = ref.watch(estimatedArrivalTimesProvider((
          trip: trip,
          stops: selectedStops,
          departureTime: trip.startedAt ?? DateTime.now(),
        )));

        final arrivalMap = <String, DateTime>{};
        for (var i = 0; i < selectedStops.length && i < arrivalTimes.length; i++) {
          arrivalMap[selectedStops[i].id] = arrivalTimes[i];
        }

        final burnRate = trip.budget != null
            ? ref.watch(budgetBurnRateProvider((trip: trip, stops: stops)))
            : null;

        return _TripDetailView(
          trip: trip,
          stops: stops,
          vehicle: vehicle,
          arrivalMap: arrivalMap,
          fuelStopIndices: fuelStopIndices,
          burnRate: burnRate,
          onToggleSelection: (stopId) => ref
              .read(tripPlanningProvider(widget.tripId).notifier)
              .toggleSelection(stopId),
          onDeleteStop: (stopId) => ref
              .read(tripPlanningProvider(widget.tripId).notifier)
              .deleteStop(stopId),
          onReorder: (oldIdx, newIdx) => ref
              .read(tripPlanningProvider(widget.tripId).notifier)
              .reorderStop(oldIdx, newIdx < oldIdx ? newIdx : newIdx - 1),
          onStatusChange: (status) => ref
              .read(tripPlanningProvider(widget.tripId).notifier)
              .updateTripStatus(status),
        );
      },
    );
  }
}

class _TripDetailView extends StatelessWidget {
  const _TripDetailView({
    required this.trip,
    required this.stops,
    required this.vehicle,
    required this.arrivalMap,
    required this.fuelStopIndices,
    required this.burnRate,
    required this.onToggleSelection,
    required this.onDeleteStop,
    required this.onReorder,
    required this.onStatusChange,
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;
  final Map<String, DateTime> arrivalMap;
  final List<int> fuelStopIndices;
  final double? burnRate;
  final void Function(String) onToggleSelection;
  final void Function(String) onDeleteStop;
  final void Function(int, int) onReorder;
  final void Function(String) onStatusChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final statusColor = tripStatusColor(trip.status);
    final title =
        trip.title ?? '${trip.startLocationName} → ${trip.endLocationName}';
    final selectedStops = stops.where((s) => s.isSelected).toList();

    final fuelStopIds = <String>{};
    if (vehicle != null) {
      final sorted = selectedStops.toList()
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
      for (final idx in fuelStopIndices) {
        if (idx < sorted.length) fuelStopIds.add(sorted[idx].id);
      }
    }

    return Scaffold(
      appBar: AppBar(
        leading: Navigator.of(context).canPop()
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => context.go('/home'),
              ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (trip.status != 'completed')
            IconButton(
              onPressed: () => context.push('/trip/${trip.id}/collaborate'),
              icon: const Icon(Icons.share_outlined, size: 22),
              tooltip: 'Share',
            ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          // Route + Status header
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Route visualization
                  Row(
                    children: [
                      Column(
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                          Container(
                            width: 1,
                            height: 20,
                            color: colorScheme.outlineVariant,
                          ),
                          Icon(Icons.location_on_rounded,
                              size: 14, color: colorScheme.tertiary),
                        ],
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              trip.startLocationName,
                              style: theme.textTheme.bodyMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              trip.endLocationName,
                              style: theme.textTheme.bodyMedium,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                      if (trip.durationDays != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: colorScheme.primaryContainer.withAlpha(80),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${trip.durationDays} day${trip.durationDays! > 1 ? 's' : ''}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      if ((trip.aiItinerary?['total_trip_hours'] as num?) != null) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: colorScheme.secondaryContainer.withAlpha(80),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '${(trip.aiItinerary!['total_trip_hours'] as num).toStringAsFixed(1)} hrs',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSecondaryContainer,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                          color: statusColor.withAlpha(20),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                            tripStatusLabel(trip.status),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                      ),
                    ],
                  ),

                  // Metadata row
                  if (trip.startedAt != null || trip.budget != null) ...[
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        if (trip.startedAt != null) ...[
                          Icon(Icons.calendar_today_rounded,
                              size: 14, color: colorScheme.onSurfaceVariant),
                          const SizedBox(width: 6),
                          Text(
                            DateFormat('MMM d, y').format(trip.startedAt!),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (trip.startedAt != null && trip.budget != null)
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 10),
                            child: Container(
                              width: 3,
                              height: 3,
                              decoration: BoxDecoration(
                                color: colorScheme.onSurfaceVariant,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        if (trip.budget != null) ...[
                          Text(
                            '₹${trip.budget!.toStringAsFixed(0)} budget',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),

          if (trip.budget != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: BudgetTracker(
                  budget: trip.budget!,
                  spent: trip.budgetSpent,
                  burnRate: burnRate,
                ),
              ),
            ),

          if (vehicle != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: FuelEstimator(
                  vehicle: vehicle!,
                  trip: trip,
                  stops: stops,
                ),
              ),
            ),

          // Reserved stops chips
          if (stops.where((s) => s.isFavorite).isNotEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                child: Builder(builder: (context) {
                  final reservedStops =
                      stops.where((s) => s.isFavorite).toList();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.bookmark_rounded,
                              size: 16, color: colorScheme.secondary),
                          const SizedBox(width: 6),
                          Text(
                            'Reserved (${reservedStops.length})',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: reservedStops
                              .map((stop) => Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: Chip(
                                      avatar: Icon(Icons.star_rounded,
                                          size: 14,
                                          color: Colors.amber.shade700),
                                      label: Text(stop.name,
                                          style: theme.textTheme.bodySmall),
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                    ),
                                  ))
                              .toList(),
                        ),
                      ),
                    ],
                  );
                }),
              ),
            ),

          // Stops header
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
              child: Row(
                children: [
                  Text('Stops', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 8),
                  Text(
                    '${selectedStops.length} of ${stops.length}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),

          if (stops.isEmpty)
            SliverToBoxAdapter(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
                child: Column(
                  children: [
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        color: colorScheme.primaryContainer.withAlpha(60),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        Icons.add_location_alt_outlined,
                        size: 28,
                        color: colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      'No stops yet',
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Tap \'Discover Places\' below to\nfind stops along your route',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            SliverReorderableList(
              itemCount: stops.length,
              onReorder: onReorder,
              itemBuilder: (context, index) {
                final stop = stops[index];
                return StopListTile(
                  key: ValueKey(stop.id),
                  stop: stop,
                  listIndex: index,
                  estimatedArrival: arrivalMap[stop.id],
                  needsFuelStop: fuelStopIds.contains(stop.id),
                  onToggleSelection: () => onToggleSelection(stop.id),
                  onDelete: () => onDeleteStop(stop.id),
                );
              },
            ),

          const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ),
      bottomNavigationBar: _ActionBar(
        trip: trip,
        stops: stops,
        vehicle: vehicle,
        onStatusChange: onStatusChange,
      ),
    );
  }
}

class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.trip,
    required this.stops,
    required this.vehicle,
    required this.onStatusChange,
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;
  final void Function(String) onStatusChange;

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
          if (trip.aiItinerary != null) ...[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => context.push('/trip/${trip.id}/map'),
                icon: const Icon(Icons.map_outlined, size: 18),
                label: const Text('Map'),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (trip.status == 'draft')
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  context.push('/trip/${trip.id}/preferences', extra: {
                    'trip': trip,
                    'stops': stops,
                    'vehicle': vehicle,
                  });
                },
                icon: const Icon(Icons.travel_explore_rounded, size: 20),
                label: const Text('Discover Places'),
              ),
            ),
          if (trip.status == 'planned' || trip.status == 'active')
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  if (trip.status == 'planned') {
                    onStatusChange('active');
                    context.push('/trip/${trip.id}/drive');
                  } else {
                    onStatusChange('completed');
                  }
                },
                icon: Icon(
                  trip.status == 'active'
                      ? Icons.check_circle_outline
                      : Icons.play_arrow_rounded,
                  size: 20,
                ),
                label: Text(trip.status == 'active' ? 'Complete' : 'Start'),
              ),
            ),
          if (trip.status == 'completed') ...[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => context.push('/trip/${trip.id}/journal'),
                icon: const Icon(Icons.book_outlined, size: 18),
                label: const Text('Journal'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: () => context.push(
                  '/trip/${trip.id}/reel',
                  extra: {'trip': trip},
                ),
                icon: const Icon(Icons.auto_stories, size: 18),
                label: const Text('Story'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
