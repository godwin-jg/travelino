import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/features/trip/presentation/widgets/budget_tracker.dart';
import 'package:travelino/features/trip/presentation/widgets/fuel_estimator.dart';
import 'package:travelino/features/trip/presentation/widgets/stop_list_tile.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

class TripDetailScreen extends ConsumerWidget {
  const TripDetailScreen({super.key, required this.tripId});

  final String tripId;

  static const _statusColors = {
    'draft': Colors.grey,
    'planned': Colors.blue,
    'active': Colors.green,
    'completed': Colors.amber,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tripAsync = ref.watch(tripDetailProvider(tripId));
    final planningState = ref.watch(tripPlanningProvider(tripId));
    final vehiclesAsync = ref.watch(vehiclesProvider);

    return tripAsync.when(
      loading: () => const Scaffold(
        body: Center(child: CircularProgressIndicator()),
      ),
      error: (err, _) => Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, size: 48),
              const SizedBox(height: 12),
              Text('Failed to load trip\n$err', textAlign: TextAlign.center),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () => ref.invalidate(tripDetailProvider(tripId)),
                child: const Text('Retry'),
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
              .read(tripPlanningProvider(tripId).notifier)
              .toggleSelection(stopId),
          onDeleteStop: (stopId) => ref
              .read(tripPlanningProvider(tripId).notifier)
              .deleteStop(stopId),
          onReorder: (oldIdx, newIdx) => ref
              .read(tripPlanningProvider(tripId).notifier)
              .reorderStop(oldIdx, newIdx < oldIdx ? newIdx : newIdx - 1),
          onStatusChange: (status) => ref
              .read(tripPlanningProvider(tripId).notifier)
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
    final statusColor =
        TripDetailScreen._statusColors[trip.status] ?? Colors.grey;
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
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (trip.status != 'completed')
            PopupMenuButton<String>(
              onSelected: (val) {
                if (val == 'share') {
                  context.push('/trip/${trip.id}/collaborate');
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(
                  value: 'share',
                  child: ListTile(
                    leading: Icon(Icons.share),
                    title: Text('Share Trip'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
              ],
            ),
        ],
      ),
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: _HeaderCard(
                trip: trip,
                statusColor: statusColor,
              ),
            ),
          ),
          if (trip.budget != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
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
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: FuelEstimator(
                  vehicle: vehicle!,
                  trip: trip,
                  stops: stops,
                ),
              ),
            ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Row(
                children: [
                  Text('Stops', style: theme.textTheme.titleSmall),
                  const SizedBox(width: 8),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: colorScheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      '${selectedStops.length}/${stops.length}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: colorScheme.onPrimaryContainer,
                      ),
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
                    const EdgeInsets.symmetric(horizontal: 20, vertical: 32),
                child: Column(
                  children: [
                    Icon(Icons.add_location_alt_outlined,
                        size: 48,
                        color: colorScheme.onSurfaceVariant.withAlpha(100)),
                    const SizedBox(height: 8),
                    Text(
                      'No stops yet',
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Generate an AI plan or view on map to add stops',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant.withAlpha(160),
                      ),
                      textAlign: TextAlign.center,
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
                  estimatedArrival: arrivalMap[stop.id],
                  needsFuelStop: fuelStopIds.contains(stop.id),
                  onToggleSelection: () => onToggleSelection(stop.id),
                  onDelete: () => onDeleteStop(stop.id),
                );
              },
            ),
          SliverToBoxAdapter(child: const SizedBox(height: 120)),
        ],
      ),
      bottomNavigationBar: _ActionBar(
        trip: trip,
        onStatusChange: onStatusChange,
      ),
    );
  }
}

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({
    required this.trip,
    required this.statusColor,
  });

  final Trip trip;
  final Color statusColor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Hero(
      tag: 'trip_${trip.id}',
      child: Card(
        elevation: 0,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      trip.title ??
                          '${trip.startLocationName} → ${trip.endLocationName}',
                      style: theme.textTheme.titleMedium,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: statusColor.withAlpha(25),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: statusColor.withAlpha(60)),
                    ),
                    child: Text(
                      trip.status[0].toUpperCase() + trip.status.substring(1),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: statusColor.shade700,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _RouteRow(
                icon: Icons.trip_origin,
                iconColor: colorScheme.primary,
                text: trip.startLocationName,
              ),
              Padding(
                padding: const EdgeInsets.only(left: 9),
                child: Container(
                  width: 2,
                  height: 16,
                  color: colorScheme.outlineVariant,
                ),
              ),
              _RouteRow(
                icon: Icons.location_on,
                iconColor: Colors.redAccent,
                text: trip.endLocationName,
              ),
              if (trip.startedAt != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Icon(Icons.calendar_today_outlined,
                        size: 14, color: colorScheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Text(
                      trip.startedAt != null
                          ? 'Started ${DateFormat.yMMMd().format(trip.startedAt!)}'
                          : 'Created ${DateFormat.yMMMd().format(trip.createdAt)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    if (trip.stayPreference.isNotEmpty) ...[
                      const Spacer(),
                      Icon(
                        trip.stayPreference == 'with'
                            ? Icons.hotel_outlined
                            : Icons.directions_car_outlined,
                        size: 14,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        trip.stayPreference == 'with'
                            ? 'With Stay'
                            : 'Without Stay',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
              if (trip.vibeTags.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: trip.vibeTags
                      .map((tag) => Chip(
                            label: Text(tag),
                            labelStyle: theme.textTheme.labelSmall,
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            padding: EdgeInsets.zero,
                          ))
                      .toList(),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _RouteRow extends StatelessWidget {
  const _RouteRow({
    required this.icon,
    required this.iconColor,
    required this.text,
  });

  final IconData icon;
  final Color iconColor;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: iconColor),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: Theme.of(context).textTheme.bodyMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }
}

class _ActionBar extends StatelessWidget {
  const _ActionBar({
    required this.trip,
    required this.onStatusChange,
  });

  final Trip trip;
  final void Function(String) onStatusChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      padding: EdgeInsets.fromLTRB(
          16, 12, 16, MediaQuery.of(context).padding.bottom + 12),
      decoration: BoxDecoration(
        color: colorScheme.surface,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withAlpha(15),
            blurRadius: 8,
            offset: const Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: OutlinedButton.icon(
              onPressed: () => context.push('/trip/${trip.id}/map'),
              icon: const Icon(Icons.map_outlined, size: 18),
              label: const Text('Map'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          const SizedBox(width: 8),
          if (trip.status == 'draft') ...[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => context.push('/trip/${trip.id}/plan'),
                icon: const Icon(Icons.auto_awesome, size: 18),
                label: const Text('AI Plan'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (trip.status == 'draft' || trip.status == 'planned')
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  onStatusChange('active');
                  context.push('/trip/${trip.id}/drive');
                },
                icon: const Icon(Icons.play_arrow_rounded),
                label: const Text('Start'),
              ),
            ),
          if (trip.status == 'active')
            Expanded(
              child: FilledButton.icon(
                onPressed: () => onStatusChange('completed'),
                icon: const Icon(Icons.check_circle_outline),
                label: const Text('Complete'),
              ),
            ),
          if (trip.status == 'completed') ...[
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => context.push('/trip/${trip.id}/journal'),
                icon: const Icon(Icons.book_outlined),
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
                icon: const Icon(Icons.auto_stories),
                label: const Text('Story'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

extension on Color {
  Color get shade700 {
    if (this is MaterialColor) return (this as MaterialColor).shade700;
    return this;
  }
}
