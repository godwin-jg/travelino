import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/providers/user_location_provider.dart';
import 'package:travelino/core/services/geocoding_service.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/trip_cache_service.dart';
import 'package:travelino/core/utils/currency_utils.dart';
import 'package:travelino/features/home/presentation/providers/home_providers.dart';
import 'package:travelino/features/map/data/stop_repository.dart';
import 'package:travelino/features/map/presentation/providers/map_providers.dart';
import 'package:travelino/features/trip/data/trip_detail_repository.dart';
import 'package:travelino/shared/models/stop.dart';
import 'package:travelino/shared/models/trip.dart';
import 'package:travelino/shared/models/vehicle.dart';

export 'package:travelino/features/map/presentation/providers/map_providers.dart'
    show tripStopsProvider;

final tripDetailProvider =
    FutureProvider.family<Trip?, String>((ref, tripId) async {
  final cache = ref.watch(tripCacheServiceProvider);
  try {
    var trip = await ref.watch(tripDetailRepositoryProvider).getTrip(tripId);
    if (trip != null && trip.currency == null) {
      // One-shot backfill for older trips that predate the currency column.
      // Best-effort: failure leaves currency null, and the UI falls back to
      // the user's profile currency.
      final country = await ref
          .read(geocodingServiceProvider)
          .countryCodeForCoordinates(trip.startLat, trip.startLng);
      final detected = currencyForCountry(country);
      if (detected != null) {
        await ref
            .read(tripDetailRepositoryProvider)
            .updateCurrency(tripId, detected);
        trip = trip.copyWith(currency: detected);
      }
    }
    if (trip != null) cache.cacheTrip(trip);
    return trip;
  } catch (e) {
    final cached = cache.getCachedTrip(tripId);
    if (cached != null) return cached;
    rethrow;
  }
});

final budgetBurnRateProvider =
    Provider.family<double, ({Trip trip, List<Stop> stops})>((ref, args) {
  final budget = args.trip.budget;
  if (budget == null || budget <= 0) return 0;
  final totalFees = args.stops
      .where((s) => s.isSelected)
      .fold<double>(0, (sum, s) => sum + s.entryFee);
  return (totalFees / budget * 100).clamp(0, 999);
});

final estimatedArrivalTimesProvider = Provider.family<List<DateTime>,
    ({Trip trip, List<Stop> stops, DateTime departureTime})>((ref, args) {
  const avgSpeedKmh = 60.0;
  final locationService = ref.watch(locationServiceProvider);
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  if (selected.isEmpty) return [];

  final arrivals = <DateTime>[];
  var currentTime = args.departureTime;
  var prevLat = args.trip.startLat;
  var prevLng = args.trip.startLng;

  for (final stop in selected) {
    final distKm =
        locationService.calculateDistance(prevLat, prevLng, stop.lat, stop.lng);
    final travelHours = distKm / avgSpeedKmh;
    currentTime =
        currentTime.add(Duration(minutes: (travelHours * 60).round()));
    arrivals.add(currentTime);
    if (stop.estimatedDurationMinutes != null) {
      currentTime =
          currentTime.add(Duration(minutes: stop.estimatedDurationMinutes!));
    }
    prevLat = stop.lat;
    prevLng = stop.lng;
  }

  return arrivals;
});

final fuelStopsNeededProvider = Provider.family<List<int>,
    ({Vehicle vehicle, Trip trip, List<Stop> stops})>((ref, args) {
  final locationService = ref.watch(locationServiceProvider);
  final tankCapacity = args.vehicle.fuelTankCapacityLiters;
  if (tankCapacity == null || tankCapacity <= 0) return [];

  final rangeKm = tankCapacity * args.vehicle.mileageKmPerLiter;
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));

  if (selected.isEmpty) return [];

  final fuelStopIndices = <int>[];
  var distSinceRefuel = 0.0;
  var prevLat = args.trip.startLat;
  var prevLng = args.trip.startLng;

  for (var i = 0; i < selected.length; i++) {
    final stop = selected[i];
    final distKm =
        locationService.calculateDistance(prevLat, prevLng, stop.lat, stop.lng);
    distSinceRefuel += distKm;
    if (distSinceRefuel >= rangeKm * 0.8) {
      fuelStopIndices.add(i);
      distSinceRefuel = 0;
    }
    prevLat = stop.lat;
    prevLng = stop.lng;
  }

  return fuelStopIndices;
});

/// Lightweight snapshot of how far along a trip the user is. Derived live
/// from GPS + the ordered list of selected stops — no extra DB columns,
/// so it's effectively free to compute and survives app restarts naturally
/// because it's recomputed from whatever the user's current position is.
///
/// Intended for display in the active-trip hero, map progress header, and
/// any other "where am I on this trip?" UI. Heuristic, not exact:
/// it's monotonic enough for UX and robust to the user wandering off-route.
class TripProgress {
  const TripProgress({
    required this.totalStops,
    required this.visitedStops,
    required this.nextStopIndex,
    required this.nextStop,
    required this.distanceToNextKm,
    required this.progressFraction,
    required this.isStarted,
  });

  /// Number of selected stops on this trip (denominator for the bar).
  final int totalStops;

  /// Stops the user is deemed to have already passed.
  final int visitedStops;

  /// Index into the selected-stops list that the user is currently heading
  /// toward. null when the trip is complete or there are no stops.
  final int? nextStopIndex;

  /// The [Stop] the user is heading to next. null at trip end / empty trip.
  final Stop? nextStop;

  /// Crow-flies distance in km from the user to [nextStop]. null when no
  /// next stop or no GPS lock yet.
  final double? distanceToNextKm;

  /// Completion ratio between 0.0 and 1.0, used to drive the progress bar.
  /// Computed as `visitedStops / totalStops`.
  final double progressFraction;

  /// True once the user has actually moved toward the first stop — used by
  /// the UI to flip CTA copy between "Start trip" and "On the road".
  final bool isStarted;

  static const empty = TripProgress(
    totalStops: 0,
    visitedStops: 0,
    nextStopIndex: null,
    nextStop: null,
    distanceToNextKm: null,
    progressFraction: 0,
    isStarted: false,
  );
}

/// Compute live progress for a trip given the current user position.
///
/// The algorithm is a simple nearest-stop heuristic:
///
/// 1. Find the stop in the ordered `selected` list that is currently
///    closest to the user (Haversine crow-flies distance).
/// 2. If that stop is within [_arrivedRadiusKm] of the user → the user has
///    "arrived" at it. visited = nearestIdx + 1, next = next-in-list.
/// 3. Otherwise the user is en-route. visited = nearestIdx, next = that
///    same stop (because they're still approaching it).
///
/// This is intentionally stateless: restart the app, keep moving, the
/// progress catches up on the next GPS fix. It's not exact (a user who
/// truly skipped a stop would still see it marked as "visited" once they
/// pass the next one) but it's monotonic for normal linear trips, which
/// is all the UI needs.
final tripProgressProvider =
    Provider.family<TripProgress, ({Trip trip, List<Stop> stops})>((ref, args) {
  final selected = args.stops.where((s) => s.isSelected).toList()
    ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
  if (selected.isEmpty) return TripProgress.empty;

  final userPos = ref.watch(userLocationProvider);
  if (userPos == null) {
    // No GPS fix yet — show "nothing visited, next = first stop". This
    // lets the UI render the progress bar in a sensible default state
    // instead of flashing empty on every cold start.
    return TripProgress(
      totalStops: selected.length,
      visitedStops: 0,
      nextStopIndex: 0,
      nextStop: selected.first,
      distanceToNextKm: null,
      progressFraction: 0,
      isStarted: args.trip.startedAt != null,
    );
  }

  final locationService = ref.watch(locationServiceProvider);
  double minDist = double.infinity;
  int nearestIdx = 0;
  for (var i = 0; i < selected.length; i++) {
    final s = selected[i];
    final d = locationService.calculateDistance(
      userPos.latitude,
      userPos.longitude,
      s.lat,
      s.lng,
    );
    if (d < minDist) {
      minDist = d;
      nearestIdx = i;
    }
  }

  // "Arrived" threshold — tuned for GPS jitter (~30m urban, ~100m rural)
  // plus a margin for parking lots and the actual POI footprint. 300m
  // means a user pulling into a temple gate is counted as arrived.
  const arrivedRadiusKm = 0.3;
  final arrived = minDist <= arrivedRadiusKm;

  // If the user is more than 100 km from the nearest stop, they're not on
  // this route yet (e.g. browsing a trip from a different country). Don't
  // count any stops as visited in that case.
  const onRouteRadiusKm = 100.0;
  final nearRoute = minDist <= onRouteRadiusKm;

  final visited = nearRoute ? (arrived ? nearestIdx + 1 : nearestIdx) : 0;
  final nextIdx = nearRoute ? (arrived ? nearestIdx + 1 : nearestIdx) : 0;
  final Stop? nextStop = nextIdx < selected.length ? selected[nextIdx] : null;
  final distToNext = nextStop == null
      ? null
      : locationService.calculateDistance(
          userPos.latitude,
          userPos.longitude,
          nextStop.lat,
          nextStop.lng,
        );

  // Started heuristic: either the trip has an explicit start timestamp,
  // or the user has moved far enough from the trip origin that we're
  // confident they're on the road. The 1km sanity check keeps us from
  // claiming "on the road" when the user just opened the app at home.
  final distFromOrigin = locationService.calculateDistance(
    userPos.latitude,
    userPos.longitude,
    args.trip.startLat,
    args.trip.startLng,
  );
  final isStarted = args.trip.startedAt != null || distFromOrigin > 1.0;

  return TripProgress(
    totalStops: selected.length,
    visitedStops: visited.clamp(0, selected.length),
    nextStopIndex: nextIdx < selected.length ? nextIdx : null,
    nextStop: nextStop,
    distanceToNextKm: distToNext,
    progressFraction: selected.isEmpty
        ? 0
        : (visited / selected.length).clamp(0.0, 1.0).toDouble(),
    isStarted: isStarted,
  );
});

class TripPlanningState {
  const TripPlanningState({
    this.stops = const [],
    this.isLoading = false,
    this.hasLoaded = false,
    this.error,
  });

  final List<Stop> stops;
  final bool isLoading;
  final bool hasLoaded;
  final String? error;

  TripPlanningState copyWith({
    List<Stop>? stops,
    bool? isLoading,
    bool? hasLoaded,
    String? error,
  }) {
    return TripPlanningState(
      stops: stops ?? this.stops,
      isLoading: isLoading ?? this.isLoading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      error: error,
    );
  }
}

class TripPlanningNotifier extends StateNotifier<TripPlanningState> {
  TripPlanningNotifier(this._ref, this._tripId)
      : super(const TripPlanningState());

  final Ref _ref;
  final String _tripId;

  Future<void> loadStops() async {
    state = state.copyWith(isLoading: true, error: null);
    final cache = _ref.read(tripCacheServiceProvider);
    try {
      final stops =
          await _ref.read(stopRepositoryProvider).getStopsForTrip(_tripId);
      // Keep stops in route order. reorderStop reindexes by list position and
      // estimatedArrivalTimesProvider accumulates along orderIndex, so the
      // rendered list must match orderIndex for arrival times to read in
      // ascending order rather than appearing scrambled.
      final ordered = [...stops]
        ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
      cache.cacheStops(_tripId, ordered);
      state =
          state.copyWith(stops: ordered, isLoading: false, hasLoaded: true);
    } catch (e) {
      final cached = cache.getCachedStops(_tripId);
      if (cached != null) {
        final ordered = [...cached]
          ..sort((a, b) => a.orderIndex.compareTo(b.orderIndex));
        state =
            state.copyWith(stops: ordered, isLoading: false, hasLoaded: true);
      } else {
        state = state.copyWith(isLoading: false, hasLoaded: true, error: e.toString());
      }
    }
  }

  Future<void> recalculateBudgetSpent() async {
    final selectedStops = state.stops.where((s) => s.isSelected);
    final totalEntryFees =
        selectedStops.fold<double>(0, (sum, s) => sum + s.entryFee);
    try {
      await _ref
          .read(tripDetailRepositoryProvider)
          .updateBudgetSpent(_tripId, totalEntryFees);
      _ref.invalidate(tripDetailProvider(_tripId));
      _ref.invalidate(recentTripsProvider);
    } catch (_) {}
  }

  Future<void> toggleSelection(String stopId) async {
    final idx = state.stops.indexWhere((s) => s.id == stopId);
    if (idx == -1) return;

    final stop = state.stops[idx];
    final updated = stop.copyWith(isSelected: !stop.isSelected);

    final newStops = List<Stop>.from(state.stops);
    newStops[idx] = updated;
    state = state.copyWith(stops: newStops);

    try {
      await _ref
          .read(stopRepositoryProvider)
          .toggleStopSelection(stopId, updated.isSelected);
      await recalculateBudgetSpent();
    } catch (_) {
      newStops[idx] = stop;
      state = state.copyWith(stops: newStops);
    }
  }

  Future<void> reorderStop(int oldIndex, int newIndex) async {
    if (oldIndex == newIndex) return;
    final newStops = List<Stop>.from(state.stops);
    final item = newStops.removeAt(oldIndex);
    newStops.insert(newIndex, item);

    final reindexed = <Stop>[];
    for (var i = 0; i < newStops.length; i++) {
      reindexed.add(newStops[i].copyWith(orderIndex: i));
    }
    state = state.copyWith(stops: reindexed);

    try {
      await _ref.read(stopRepositoryProvider).reorderStops(_tripId, reindexed);
    } catch (_) {}
  }

  /// Bulk-toggle all stops of [category].
  /// Pass `null` to target every stop ("All").
  /// If every affected stop is already selected → deselects all; otherwise
  /// selects all. Single DB round-trip via [StopRepository.bulkSetSelection].
  Future<void> bulkToggleCategory(String? category) async {
    final affected = category == null
        ? state.stops
        : state.stops.where((s) => s.category == category).toList();
    if (affected.isEmpty) return;

    final allSelected = affected.every((s) => s.isSelected);
    final newValue = !allSelected;

    final oldStops = state.stops;
    final newStops = state.stops
        .map((s) => (category == null || s.category == category)
            ? s.copyWith(isSelected: newValue)
            : s)
        .toList();
    state = state.copyWith(stops: newStops);

    try {
      await _ref
          .read(stopRepositoryProvider)
          .bulkSetSelection(affected.map((s) => s.id).toList(),
              isSelected: newValue);
      await recalculateBudgetSpent();
    } catch (_) {
      state = state.copyWith(stops: oldStops);
    }
  }

  Future<void> deleteStop(String stopId) async {
    final oldStops = state.stops;
    final newStops = oldStops.where((s) => s.id != stopId).toList();
    state = state.copyWith(stops: newStops);

    try {
      await _ref.read(stopRepositoryProvider).deleteStop(stopId);
      _ref.invalidate(tripStopsProvider(_tripId));
      await recalculateBudgetSpent();
    } catch (_) {
      state = state.copyWith(stops: oldStops);
    }
  }

  Future<void> updateTripStatus(String status) async {
    try {
      await _ref
          .read(tripDetailRepositoryProvider)
          .updateTripStatus(_tripId, status);
      _ref.invalidate(tripDetailProvider(_tripId));
      _ref.invalidate(recentTripsProvider);
    } catch (_) {}
  }
}

final tripPlanningProvider = StateNotifierProvider.family<TripPlanningNotifier,
    TripPlanningState, String>((ref, tripId) {
  final notifier = TripPlanningNotifier(ref, tripId);
  notifier.loadStops();
  return notifier;
});
