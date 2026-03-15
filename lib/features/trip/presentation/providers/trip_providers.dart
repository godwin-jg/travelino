import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:travelino/core/services/location_service.dart';
import 'package:travelino/core/services/trip_cache_service.dart';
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
    final trip = await ref.watch(tripDetailRepositoryProvider).getTrip(tripId);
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
      cache.cacheStops(_tripId, stops);
      state = state.copyWith(stops: stops, isLoading: false, hasLoaded: true);
    } catch (e) {
      final cached = cache.getCachedStops(_tripId);
      if (cached != null) {
        state = state.copyWith(stops: cached, isLoading: false, hasLoaded: true);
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
