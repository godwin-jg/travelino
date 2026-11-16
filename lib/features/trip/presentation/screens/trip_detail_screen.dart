import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import 'package:travelino/core/providers/profile_currency_provider.dart';
import 'package:travelino/core/router/back_navigation.dart';
import 'package:travelino/core/theme/category_colors.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/profile/presentation/providers/profile_providers.dart';
import 'package:travelino/features/trip/presentation/providers/trip_providers.dart';
import 'package:travelino/features/trip/presentation/widgets/budget_tracker.dart';
import 'package:travelino/features/trip/presentation/widgets/fuel_estimator.dart';
import 'package:travelino/features/trip/presentation/widgets/stop_list_tile.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';
import 'package:travelino/shared/widgets/bottom_action_bar.dart';
import 'package:travelino/core/ui/widgets/app_toast.dart';

class TripDetailScreen extends ConsumerStatefulWidget {
  const TripDetailScreen({super.key, required this.tripId});

  final String tripId;

  @override
  ConsumerState<TripDetailScreen> createState() => _TripDetailScreenState();
}

class _TripDetailScreenState extends ConsumerState<TripDetailScreen> {
  bool _didAutoRedirect = false;

  /// Read at call time, so a tap never reaches a notifier that was replaced.
  TripPlanningNotifier get _planner =>
      ref.read(tripPlanningProvider(widget.tripId).notifier);

  /// Runs a stop/trip write and tells the user when it didn't go through
  /// (the editor has already rolled its local change back).
  Future<bool> _report(Future<bool> write, String failureMessage) async {
    final ok = await write;
    if (!ok && mounted) context.showErrorToast(failureMessage);
    return ok;
  }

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

        // Auto-redirect to preferences ONLY for brand-new drafts — i.e. no
        // stops AND no saved AI plan. Once a plan exists we must never
        // redirect, otherwise the user returning from /map loses the path
        // back to their generated itinerary.
        if (!_didAutoRedirect &&
            trip.status == 'draft' &&
            stops.isEmpty &&
            trip.aiItinerary == null &&
            planningState.hasLoaded &&
            planningState.error == null) {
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
              ScaffoldMessenger.of(context).clearSnackBars();
              context.showInfoToast("Let's set up your trip preferences");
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

        return _TripDetailView(
          trip: trip,
          stops: stops,
          vehicle: vehicle,
          arrivalMap: arrivalMap,
          fuelStopIndices: fuelStopIndices,
          onToggleSelection: (stopId) => _report(
            _planner.toggleSelection(stopId),
            'Could not update the stop. Please try again.',
          ),
          onDeleteStop: (stopId) => _report(
            _planner.deleteStop(stopId),
            'Could not remove the stop. Please try again.',
          ),
          onReorder: (oldIdx, newIdx) => _report(
            _planner.reorderStop(oldIdx, newIdx < oldIdx ? newIdx : newIdx - 1),
            'Could not save the new order. Please try again.',
          ),
          onBulkToggleCategory: (category) => _report(
            _planner.bulkToggleCategory(category),
            'Could not update the stops. Please try again.',
          ),
          onStatusChange: (status) => _report(
            _planner.updateTripStatus(status),
            'Could not update the trip. Check your connection and try again.',
          ),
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
    required this.onToggleSelection,
    required this.onDeleteStop,
    required this.onReorder,
    required this.onBulkToggleCategory,
    required this.onStatusChange,
  });

  final Trip trip;
  final List<Stop> stops;
  final Vehicle? vehicle;
  final Map<String, DateTime> arrivalMap;
  final List<int> fuelStopIndices;
  final void Function(String) onToggleSelection;
  final void Function(String) onDeleteStop;
  final void Function(int, int) onReorder;
  final void Function(String? category) onBulkToggleCategory;
  final Future<bool> Function(String) onStatusChange;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final effectiveStatus = trip.effectiveStatus;
    final statusColor = tripStatusColor(effectiveStatus);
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

    return PopScope(
      canPop: Navigator.of(context).canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) context.go('/home');
      },
      child: Scaffold(
      appBar: AppBar(
        leading: Navigator.of(context).canPop()
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => context.go('/home'),
              ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          if (effectiveStatus != 'completed')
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
                            tripStatusLabel(effectiveStatus),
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
                          Consumer(builder: (context, ref, _) {
                            final profileCurrency =
                                ref.watch(profileCurrencyProvider);
                            return Text(
                              '${formatPrice(trip.budget!, currencyCode: trip.currency ?? profileCurrency, profileCurrencyCode: profileCurrency)} budget',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            );
                          }),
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
                child: Consumer(builder: (context, ref, _) {
                  final profileCurrency = ref.watch(profileCurrencyProvider);
                  return BudgetTracker(
                    budget: trip.budget!,
                    spent: selectedEntryFees(stops),
                    currencyCode: trip.currency ?? profileCurrency,
                    profileCurrencyCode: profileCurrency,
                  );
                }),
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

          // Category filter bar — only shown when there are 2+ distinct categories
          if (stops.length > 1 &&
              stops.map((s) => s.category).toSet().length > 1)
            SliverPersistentHeader(
              pinned: true,
              delegate: _FilterBarDelegate(
                child: _CategoryFilterBar(
                  stops: stops,
                  onToggle: onBulkToggleCategory,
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
                return Consumer(
                  key: ValueKey(stop.id),
                  builder: (context, ref, _) {
                    final profileCurrency =
                        ref.watch(profileCurrencyProvider);
                    return StopListTile(
                      stop: stop,
                      listIndex: index,
                      estimatedArrival: arrivalMap[stop.id],
                      needsFuelStop: fuelStopIds.contains(stop.id),
                      currencyCode: trip.currency ?? profileCurrency,
                      profileCurrencyCode: profileCurrency,
                      onToggleSelection: () => onToggleSelection(stop.id),
                      onDelete: () => onDeleteStop(stop.id),
                    );
                  },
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
  final Future<bool> Function(String) onStatusChange;

  /// Opens drive mode, marking a planned trip active first. Stays here if
  /// that write fails, rather than driving a trip the app still thinks
  /// hasn't started.
  Future<void> _startTrip(BuildContext context) async {
    if (trip.effectiveStatus == 'planned' &&
        !await onStatusChange('active')) {
      return;
    }
    if (context.mounted) context.push('/trip/${trip.id}/drive');
  }

  @override
  Widget build(BuildContext context) {
    final effectiveStatus = trip.effectiveStatus;

    const _kBtnHeight = 48.0;
    const _filledStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, _kBtnHeight)),
      maximumSize: WidgetStatePropertyAll(Size(double.infinity, _kBtnHeight)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    const _outlinedStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, _kBtnHeight)),
      maximumSize: WidgetStatePropertyAll(Size(double.infinity, _kBtnHeight)),
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return BottomActionBar(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          if (effectiveStatus == 'draft' && trip.aiItinerary == null)
            Expanded(
              child: FilledButton.icon(
                style: _filledStyle,
                onPressed: () {
                  context.push('/trip/${trip.id}/preferences', extra: {
                    'trip': trip,
                    'stops': stops,
                    'vehicle': vehicle,
                  });
                },
                icon: const Icon(Icons.travel_explore_rounded, size: 20),
                label: const Text('Discover Places', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
          if (trip.aiItinerary != null && effectiveStatus != 'completed') ...[
            Expanded(
              child: OutlinedButton.icon(
                style: _outlinedStyle,
                onPressed: () => popOrGo(context, '/trip/${trip.id}'),
                icon: const Icon(Icons.auto_awesome, size: 18),
                label: const Text('View Plan', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: _filledStyle,
                onPressed: () => _startTrip(context),
                icon: const Icon(Icons.play_arrow_rounded, size: 20),
                label: const Text('Start Trip', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
          ],
          if (trip.aiItinerary == null && effectiveStatus == 'planned')
            Expanded(
              child: FilledButton.icon(
                style: _filledStyle,
                onPressed: () => _startTrip(context),
                icon: const Icon(Icons.play_arrow_rounded, size: 20),
                label: const Text('Start Trip', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
          if (effectiveStatus == 'completed') ...[
            if (trip.aiItinerary != null) ...[
              Expanded(
                child: OutlinedButton.icon(
                  style: _outlinedStyle,
                  onPressed: () => popOrGo(context, '/trip/${trip.id}'),
                  icon: const Icon(Icons.auto_awesome, size: 18),
                  label: const Text('Plan', overflow: TextOverflow.ellipsis, maxLines: 1),
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: OutlinedButton.icon(
                style: _outlinedStyle,
                onPressed: () => context.push('/trip/${trip.id}/journal'),
                icon: const Icon(Icons.book_outlined, size: 18),
                label: const Text('Journal', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                style: _filledStyle,
                onPressed: () => context.push(
                  '/trip/${trip.id}/reel',
                  extra: {'trip': trip},
                ),
                icon: const Icon(Icons.auto_stories, size: 18),
                label: const Text('Story', overflow: TextOverflow.ellipsis, maxLines: 1),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Sticky header delegate for the category filter bar
// ---------------------------------------------------------------------------

class _FilterBarDelegate extends SliverPersistentHeaderDelegate {
  const _FilterBarDelegate({required this.child});

  final Widget child;

  static const _height = 50.0;

  @override
  double get minExtent => _height;
  @override
  double get maxExtent => _height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: child,
    );
  }

  @override
  bool shouldRebuild(_FilterBarDelegate old) => old.child != child;
}

// Category filter bar — Google Maps-style horizontal chip row
// ---------------------------------------------------------------------------

class _CategoryFilterBar extends StatelessWidget {
  const _CategoryFilterBar({
    required this.stops,
    required this.onToggle,
  });

  final List<Stop> stops;
  final void Function(String? category) onToggle;

  static const _icons = <String, IconData>{
    'temple': Icons.temple_hindu,
    'mountain': Icons.terrain,
    'beach': Icons.beach_access,
    'waterfall': Icons.water,
    'museum': Icons.museum,
    'restaurant': Icons.restaurant,
    'cafe': Icons.local_cafe,
    'hotel': Icons.hotel,
    'petrol_station': Icons.local_gas_station,
    'ev_station': Icons.electric_bolt,
    'parking': Icons.local_parking,
    'viewpoint': Icons.photo_camera_outlined,
    'park': Icons.park,
    'market': Icons.store,
  };

  static const _labels = <String, String>{
    'temple': 'Temple',
    'mountain': 'Mountain',
    'beach': 'Beach',
    'waterfall': 'Waterfall',
    'museum': 'Museum',
    'restaurant': 'Restaurant',
    'cafe': 'Cafe',
    'hotel': 'Hotel',
    'petrol_station': 'Fuel',
    'ev_station': 'EV',
    'parking': 'Parking',
    'viewpoint': 'Viewpoint',
    'park': 'Park',
    'market': 'Market',
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;

    // Unique categories in insertion order (preserves stop ordering).
    final categories = stops.map((s) => s.category).whereType<String>().toSet().toList();

    final allSelected = stops.every((s) => s.isSelected);
    final allTotal = stops.length;
    final allSelectedCount = stops.where((s) => s.isSelected).length;

    return SizedBox(
      height: 50,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
        children: [
          // "All" chip
          _CategoryChip(
            icon: Icons.select_all_rounded,
            label: 'All',
            selected: allSelectedCount,
            total: allTotal,
            isAllSelected: allSelected,
            color: colorScheme.primary,
            onTap: () => onToggle(null),
          ),
          ...categories.map((cat) {
            final catStops = stops.where((s) => s.category == cat).toList();
            final catSelected = catStops.where((s) => s.isSelected).length;
            final icon = _icons[cat] ?? Icons.place_rounded;
            final label = _labels[cat] ?? cat[0].toUpperCase() + cat.substring(1);
            final color = categoryColor(cat);
            return _CategoryChip(
              icon: icon,
              label: label,
              selected: catSelected,
              total: catStops.length,
              isAllSelected: catSelected == catStops.length,
              color: color,
              onTap: () => onToggle(cat),
            );
          }),
        ],
      ),
    );
  }
}

class _CategoryChip extends StatelessWidget {
  const _CategoryChip({
    required this.icon,
    required this.label,
    required this.selected,
    required this.total,
    required this.isAllSelected,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final int selected;
  final int total;
  final bool isAllSelected;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final theme = Theme.of(context);

    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          decoration: BoxDecoration(
            color: isAllSelected ? color.withAlpha(20) : colorScheme.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isAllSelected
                  ? color.withAlpha(120)
                  : colorScheme.outlineVariant,
              width: isAllSelected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: isAllSelected ? color : colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: isAllSelected ? color : colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 5),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: isAllSelected
                      ? color.withAlpha(30)
                      : colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  selected == total ? '$total' : '$selected/$total',
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
                    color: isAllSelected ? color : colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
